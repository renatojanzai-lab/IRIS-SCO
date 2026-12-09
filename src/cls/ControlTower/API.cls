Include %occStatus

Class ControlTower.API Extends %CSP.REST
{

Parameter CONTENTTYPE = "application/json; charset=UTF-8";

XData UrlMap
{
<Routes>
<Route Url="/health" Method="GET" Call="Health"/>
<Route Url="/next-lot" Method="GET" Call="NextLot"/>
<Route Url="/supplier-performance" Method="GET" Call="SupplierPerformance"/>
<Route Url="/overview" Method="GET" Call="Overview"/>
<Route Url="/humidity" Method="GET" Call="GetHumidity"/>
<Route Url="/humidity/ingest" Method="POST" Call="IngestHumidity"/>
<Route Url="/humidity/replay" Method="POST" Call="ReplayHumidity"/>
<Route Url="/humidity/live" Method="POST" Call="LiveHumidity"/>
<Route Url="/issues/close" Method="POST" Call="CloseIssue"/>
</Routes>
}

ClassMethod Health() As %Status
{
    set ret = ""
    try {
        set result = {}
        set result.status = "ok"
        set result.mode = "live"
        set result.scoVersion = ##class(ControlTower.Parameters).SCOVersion()
        set result.irisVersion = $ZVERSION
        set result.namespace = $NAMESPACE
        set result.snapshot = ##class(ControlTower.Parameters).SnapshotDate() _ "T23:59:59"
        set ret = ..WriteJSON(result)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod NextLot() As %Status
{
    set ret = ""
    try {
        set item = $ZCONVERT($ZSTRIP(%request.Get("item"), "<>W"), "U")
        if item = "" {
            set ret = ..WriteError(400, "INVALID_REQUEST", "The item query parameter is required.")
            quit
        }
        set location = $ZCONVERT($ZSTRIP(%request.Get("location"), "<>W"), "U")
        if location = "" set location = ##class(ControlTower.Parameters).DefaultLocation()

        set result = {}
        set result.item = item
        set result.location = location
        set result.snapshot = ##class(ControlTower.Parameters).SnapshotDate() _ "T23:59:59"
        set result.shipByCutoff = ##class(ControlTower.Parameters).LotCutoffDate() _ "T00:00:00"
        set result.considered = 0
        set result.eligibleCount = 0
        set result.skipped = {"nonPositive": 0, "expired": 0, "tooSoon": 0, "invalid": 0}
        do result.%Set("lot", "", "null")

        set sql = "SELECT uid, productId, siteLocationId, quantity, quantityReserved, quantityUom, expirationDate "
        set sql = sql _ "FROM SC_Data.ProductInventory WHERE productId = ? AND siteLocationId = ? ORDER BY expirationDate, uid"
        set statement = ..Prepare(sql)
        set rows = statement.%Execute(item, location)
        do ..CheckRows(rows)
        while rows.%Next() {
            set result.considered = result.considered + 1
            set available = +rows.%Get("quantity") - +rows.%Get("quantityReserved")
            if available <= 0 {
                set result.skipped.nonPositive = result.skipped.nonPositive + 1
                continue
            }
            set expiration = rows.%Get("expirationDate")
            set expirationDay = ..DateNumber(expiration)
            if expirationDay = "" {
                set result.skipped.invalid = result.skipped.invalid + 1
                continue
            }
            if expirationDay <= ##class(ControlTower.Parameters).SnapshotHorolog() {
                set result.skipped.expired = result.skipped.expired + 1
                continue
            }
            if expirationDay < ##class(ControlTower.Parameters).LotCutoffHorolog() {
                set result.skipped.tooSoon = result.skipped.tooSoon + 1
                continue
            }
            set result.eligibleCount = result.eligibleCount + 1
            if result.eligibleCount = 1 {
                set lot = {}
                set lot.id = rows.%Get("uid")
                set lot.productId = rows.%Get("productId")
                set lot.locationId = rows.%Get("siteLocationId")
                set lot.quantity = available
                set lot.uom = rows.%Get("quantityUom")
                set lot.expirationDate = ..ISO(expiration)
                set lot.daysToExpiry = expirationDay - ##class(ControlTower.Parameters).SnapshotHorolog()
                set result.lot = lot
            }
        }
        if result.eligibleCount = 0 {
            set result.message = "No lot has positive stock and at least 21 days of shelf life."
        } else {
            set result.message = "Earliest shippable lot: stock is positive, it is not expired, and its expiration is on or after 2027-01-01."
        }
        set ret = ..WriteJSON(result)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod SupplierPerformance() As %Status
{
    set ret = ""
    try {
        set result = {}
        set result.snapshot = ##class(ControlTower.Parameters).SnapshotDate() _ "T23:59:59"
        set result.suppliers = ..SupplierData()
        set ret = ..WriteJSON(result)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod SupplierData() As %DynamicArray [ Private ]
{
    set suppliers = []
    set sql = "SELECT s.uid AS supplierId, s.name AS name, s.type AS supplierType, "
    set sql = sql _ "(SELECT COUNT(*) FROM SC_Data.SupplyShipment sh WHERE sh.supplierId = s.uid AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) IS NOT NULL) AS completedShipments, "
    set sql = sql _ "(SELECT COUNT(*) FROM SC_Data.SupplyShipment sh WHERE sh.supplierId = s.uid AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) IS NOT NULL AND sh.requestedTimeOfArrival IS NOT NULL) AS ratedShipments, "
    set sql = sql _ "(SELECT COUNT(*) FROM SC_Data.SupplyShipment sh WHERE sh.supplierId = s.uid AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) IS NOT NULL AND sh.requestedTimeOfArrival IS NOT NULL AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) > sh.requestedTimeOfArrival) AS lateShipments, "
    set sql = sql _ "(SELECT COALESCE(AVG(DATEDIFF('second', sh.requestedTimeOfArrival, COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime)) / 3600.0), 0) FROM SC_Data.SupplyShipment sh WHERE sh.supplierId = s.uid AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) IS NOT NULL AND sh.requestedTimeOfArrival IS NOT NULL AND COALESCE(sh.actualTimeOfArrival, sh.deliveredDateTime) > sh.requestedTimeOfArrival) AS averageLateHours, "
    set sql = sql _ "(SELECT COUNT(*) FROM SC_Data.PurchaseOrder po WHERE po.supplierId = s.uid AND po.orderStatus IN ('Open', 'PartialShip')) AS openOrders, "
    set sql = sql _ "(SELECT COUNT(*) FROM SC_Data.PurchaseOrder po WHERE po.supplierId = s.uid AND po.orderStatus IN ('Open', 'PartialShip') AND CAST(po.requestedDeliveryDate AS DATE) < ?) AS overdueOrders "
    set sql = sql _ "FROM SC_Data.Supplier s ORDER BY s.uid"
    set statement = ..Prepare(sql)
    set rows = statement.%Execute(##class(ControlTower.Parameters).SnapshotDate())
    do ..CheckRows(rows)
    while rows.%Next() {
        set supplier = {}
        set supplier.id = rows.%Get("supplierId")
        set supplier.name = rows.%Get("name")
        set supplier.type = rows.%Get("supplierType")
        set supplier.completedShipments = +rows.%Get("completedShipments")
        set supplier.totalShipments = +rows.%Get("ratedShipments")
        set supplier.lateShipments = +rows.%Get("lateShipments")
        set supplier.onTimeShipments = supplier.totalShipments - supplier.lateShipments
        if supplier.totalShipments > 0 {
            set onTime = 100 * supplier.onTimeShipments / supplier.totalShipments
        } else {
            set onTime = 0
        }
        set supplier.onTimePercent = +$JUSTIFY(onTime, 0, 2)
        set averageLateHours = +$JUSTIFY(+rows.%Get("averageLateHours"), 0, 2)
        set supplier.averageLateHours = averageLateHours
        set supplier.openOrders = +rows.%Get("openOrders")
        set supplier.overdueOrders = +rows.%Get("overdueOrders")
        set supplier.risk = ##class(ControlTower.SupplierRisk).Score(supplier.onTimePercent, supplier.lateShipments, supplier.overdueOrders, averageLateHours)
        set supplier.riskScore = supplier.risk
        set supplier.riskBand = ##class(ControlTower.SupplierRisk).RiskBand(supplier.risk)
        set reasons = []
        do reasons.%Push(supplier.onTimePercent _ "% on time across " _ supplier.totalShipments _ " delivered shipments")
        if supplier.lateShipments > 0 do reasons.%Push(supplier.lateShipments _ " late deliveries averaging " _ averageLateHours _ " hours")
        if supplier.overdueOrders > 0 do reasons.%Push(supplier.overdueOrders _ " purchase orders are overdue")
        if supplier.lateShipments = 0, supplier.overdueOrders = 0 do reasons.%Push("No late deliveries or overdue purchase orders")
        set supplier.reasons = reasons
        do suppliers.%Push(supplier)
    }
    quit suppliers
}

ClassMethod Overview() As %Status
{
    set ret = ""
    try {
        set suppliers = ..SupplierData()
        set inventory = ..InventoryData()
        set sales = ..SalesData()
        set humidity = ##class(ControlTower.Humidity).Summary(100)
        set delivered = 0, onTime = 0
        for index = 0:1:suppliers.%Size() - 1 {
            set supplier = suppliers.%Get(index)
            set delivered = delivered + supplier.totalShipments
            set onTime = onTime + supplier.onTimeShipments
        }
        set openIssues = 0
        for index = 0:1:humidity.issues.%Size() - 1 {
            if humidity.issues.%Get(index).status = "Open" set openIssues = openIssues + 1
        }
        set kpis = {}
        set kpis.supplierOnTimePercent = 0
        if delivered > 0 set kpis.supplierOnTimePercent = +$JUSTIFY(100 * onTime / delivered, 0, 2)
        set kpis.deliveredShipments = delivered
        set kpis.expiringInventoryPercent = inventory.expiringInventoryPercent
        set kpis.lateSalesOrders = sales.lateOrders.%Size()
        set kpis.lateSalesValue = sales.lateSalesValue
        set kpis.openHumidityIssues = openIssues

        set result = {}
        set result.mode = "live"
        set result.snapshot = ##class(ControlTower.Parameters).SnapshotDate() _ "T23:59:59"
        set result.snapshotDisplay = "Dec 11 2026"
        set result.source = {"type": "sco", "label": "LIVE SCO", "detail": "Live SC_Data tables and Control Tower humidity persistence."}
        set result.kpis = kpis
        set result.suppliers = suppliers
        set result.inventory = inventory
        set result.lateOrders = sales.lateOrders
        set result.revenue = sales.revenue
        set result.revenueTotal = sales.revenueTotal
        set result.humidity = humidity
        set result.actions = ..ActionData(suppliers, inventory, sales, humidity)
        set ret = ..WriteJSON(result)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod InventoryData() As %DynamicObject [ Private ]
{
    set available = "quantity - COALESCE(quantityReserved, 0)"
    set sql = "SELECT COALESCE(SUM(CASE WHEN " _ available _ " > 0 THEN " _ available _ " ELSE 0 END), 0) AS totalQuantity, "
    set sql = sql _ "COALESCE(SUM(CASE WHEN " _ available _ " > 0 AND expirationDate IS NOT NULL AND CAST(expirationDate AS DATE) > ? AND CAST(expirationDate AS DATE) <= ? THEN " _ available _ " ELSE 0 END), 0) AS expiringQuantity, "
    set sql = sql _ "COALESCE(SUM(CASE WHEN " _ available _ " > 0 AND expirationDate IS NOT NULL AND CAST(expirationDate AS DATE) <= ? THEN " _ available _ " ELSE 0 END), 0) AS expiredQuantity, "
    set sql = sql _ "COALESCE(SUM(CASE WHEN " _ available _ " > 0 AND expirationDate IS NOT NULL AND CAST(expirationDate AS DATE) <= ? THEN 1 ELSE 0 END), 0) AS atRiskLotCount "
    set sql = sql _ "FROM SC_Data.ProductInventory"
    set statement = ..Prepare(sql)
    set snapshot = ##class(ControlTower.Parameters).SnapshotDate()
    set watch = ##class(ControlTower.Parameters).ExpiryWatchDate()
    set rows = statement.%Execute(snapshot, watch, snapshot, watch)
    do ..CheckRows(rows)
    do rows.%Next()
    set inventory = {}
    set inventory.totalQuantity = +rows.%Get("totalQuantity")
    set inventory.expiringQuantity = +rows.%Get("expiringQuantity")
    set inventory.expiredQuantity = +rows.%Get("expiredQuantity")
    set inventory.atRiskQuantity = inventory.expiringQuantity + inventory.expiredQuantity
    set inventory.atRiskLotCount = +rows.%Get("atRiskLotCount")
    set inventory.expiringInventoryPercent = 0
    if inventory.totalQuantity > 0 set inventory.expiringInventoryPercent = +$JUSTIFY(100 * inventory.atRiskQuantity / inventory.totalQuantity, 0, 2)
    set inventory.watchCutoff = $ZDATE(##class(ControlTower.Parameters).ExpiryWatchHorolog() + 1, 3) _ "T00:00:00"
    set inventory.atRiskLots = []

    set sql = "SELECT uid, productId, siteLocationId, quantity, quantityReserved, quantityUom, expirationDate "
    set sql = sql _ "FROM SC_Data.ProductInventory WHERE quantity - COALESCE(quantityReserved, 0) > 0 "
    set sql = sql _ "AND expirationDate IS NOT NULL AND CAST(expirationDate AS DATE) <= ? ORDER BY expirationDate, uid"
    set statement = ..Prepare(sql)
    set rows = statement.%Execute(watch)
    do ..CheckRows(rows)
    while rows.%Next() {
        set expirationDay = ..DateNumber(rows.%Get("expirationDate"))
        if expirationDay = "" continue
        set lot = {}
        set lot.id = rows.%Get("uid")
        set lot.productId = rows.%Get("productId")
        set lot.locationId = rows.%Get("siteLocationId")
        set lot.quantity = +rows.%Get("quantity") - +rows.%Get("quantityReserved")
        set lot.uom = rows.%Get("quantityUom")
        set lot.expirationDate = ..ISO(rows.%Get("expirationDate"))
        do lot.%Set("expired", (expirationDay <= ##class(ControlTower.Parameters).SnapshotHorolog()), "boolean")
        do inventory.atRiskLots.%Push(lot)
    }
    quit inventory
}

ClassMethod SalesData() As %DynamicObject [ Private ]
{
    set sales = {}
    set sales.lateOrders = []
    set sales.lateSalesValue = 0
    set sql = "SELECT o.uid, o.customerId, c.name AS customerName, o.orderStatus, o.orderValue, "
    set sql = sql _ "o.requestedDeliveryDate FROM SC_Data.SalesOrder o "
    set sql = sql _ "LEFT JOIN SC_Data.Customer c ON c.uid = o.customerId "
    set sql = sql _ "WHERE o.orderStatus IN (?, ?) AND CAST(o.requestedDeliveryDate AS DATE) < ? "
    set sql = sql _ "ORDER BY o.requestedDeliveryDate, o.orderValue DESC, o.uid"
    set statement = ..Prepare(sql)
    set rows = statement.%Execute("Open", "PartialShip", ##class(ControlTower.Parameters).SnapshotDate())
    do ..CheckRows(rows)
    while rows.%Next() {
        set order = {}
        set order.id = rows.%Get("uid")
        set order.customerId = rows.%Get("customerId")
        set order.customerName = rows.%Get("customerName")
        if order.customerName = "" set order.customerName = order.customerId
        set order.status = rows.%Get("orderStatus")
        set order.value = +rows.%Get("orderValue")
        set order.currency = "USD"
        set order.requestedDeliveryDate = ..ISO(rows.%Get("requestedDeliveryDate"))
        set requestedDay = ..DateNumber(order.requestedDeliveryDate)
        set order.daysLate = ##class(ControlTower.Parameters).SnapshotHorolog() - requestedDay
        set sales.lateSalesValue = sales.lateSalesValue + order.value
        do sales.lateOrders.%Push(order)
    }
    set sales.lateSalesValue = +$JUSTIFY(sales.lateSalesValue, 0, 2)
    set sales.revenue = []
    set sales.revenueTotal = 0
    set sql = "SELECT l.productId, p.name AS productName, COALESCE(SUM(l.value), 0) AS revenue, "
    set sql = sql _ "COALESCE(SUM(l.quantity), 0) AS quantity, COUNT(DISTINCT o.uid) AS orderCount "
    set sql = sql _ "FROM SC_Data.SalesOrderLine l JOIN SC_Data.SalesOrder o ON o.uid = l.salesOrderId "
    set sql = sql _ "LEFT JOIN SC_Data.Product p ON p.uid = l.productId "
    set sql = sql _ "WHERE LOWER(COALESCE(o.orderStatus, '')) NOT IN ('cancelled', 'canceled') "
    set sql = sql _ "GROUP BY l.productId, p.name ORDER BY revenue DESC, l.productId"
    set statement = ..Prepare(sql)
    set rows = statement.%Execute()
    do ..CheckRows(rows)
    while rows.%Next() {
        set product = {}
        set product.productId = rows.%Get("productId")
        set product.productName = rows.%Get("productName")
        if product.productName = "" set product.productName = product.productId
        set product.revenue = +$JUSTIFY(+rows.%Get("revenue"), 0, 2)
        set product.quantity = +rows.%Get("quantity")
        set product.orderCount = +rows.%Get("orderCount")
        set product.currency = "USD"
        set sales.revenueTotal = sales.revenueTotal + product.revenue
        do sales.revenue.%Push(product)
    }
    set sales.revenueTotal = +$JUSTIFY(sales.revenueTotal, 0, 2)
    quit sales
}

ClassMethod ActionData(suppliers As %DynamicArray, inventory As %DynamicObject, sales As %DynamicObject, humidity As %DynamicObject) As %DynamicArray [ Private ]
{
    set actions = []
    for rank = 1:1:3 {
        set best = -1, bestRisk = -1
        for index = 0:1:suppliers.%Size() - 1 {
            if $DATA(selected(index)) continue
            set supplier = suppliers.%Get(index)
            if supplier.risk > bestRisk set best = index, bestRisk = supplier.risk
        }
        if best = -1 set rank = 3 continue
        set selected(best) = 1
        if bestRisk > 0 {
            set supplier = suppliers.%Get(best)
            set severity = $SELECT(bestRisk >= 70:"critical", bestRisk >= 45:"high", 1:"medium")
            set title = "Review " _ supplier.name _ " recovery plan"
            set decision = "Call the supplier before noon; confirm dates for " _ supplier.overdueOrders _ " overdue POs and review " _ supplier.lateShipments _ " late deliveries."
            set action = ..Action("supplier-" _ supplier.id, severity, bestRisk, "Supplier", title, decision)
            set action.supplierId = supplier.id
            set action.risk = bestRisk
            do ..AddAction(actions, action)
        }
    }

    set limit = sales.lateOrders.%Size()
    if limit > 3 set limit = 3
    for index = 0:1:limit - 1 {
        set order = sales.lateOrders.%Get(index)
        set severity = $SELECT(order.daysLate >= 14:"critical", order.daysLate >= 7:"high", 1:"medium")
        set priority = order.daysLate + order.value / 1000
        set title = "Recover " _ order.customerName _ " order " _ $EXTRACT(order.id, 1, 8)
        set decision = "Reconfirm the promise date and allocate available stock now; the order is " _ order.daysLate _ " days late and worth $" _ order.value _ "."
        set action = ..Action("sales-" _ order.id, severity, priority, "Customer", title, decision)
        set action.orderId = order.id
        set action.daysLate = order.daysLate
        do ..AddAction(actions, action)
    }

    set limit = inventory.atRiskLots.%Size()
    if limit > 2 set limit = 2
    for index = 0:1:limit - 1 {
        set lot = inventory.atRiskLots.%Get(index)
        set severity = $SELECT(lot.expired:"critical", 1:"high")
        set priority = $SELECT(lot.expired:100, 1:60)
        set shortDated = ..DateNumber(lot.expirationDate) < ##class(ControlTower.Parameters).LotCutoffHorolog()
        set verb = $SELECT(lot.expired:"Quarantine", shortDated:"Review", 1:"Prioritize")
        set title = verb _ " " _ lot.productId _ " lot " _ $EXTRACT(lot.id, 1, 8)
        if lot.expired {
            set decision = "Block allocation and inspect " _ lot.quantity _ " " _ lot.uom _ " for disposal."
        } elseif shortDated {
            set decision = "Hold routine shipment of " _ lot.quantity _ " " _ lot.uom _ " and request quality review; this lot expires inside the 21-day shipping cutoff."
        } else {
            set decision = "Use FEFO for " _ lot.quantity _ " " _ lot.uom _ " before " _ $EXTRACT(lot.expirationDate, 1, 10) _ "; this lot is inside the 45-day watch window."
        }
        set action = ..Action("lot-" _ lot.id, severity, priority, "Inventory", title, decision)
        set action.item = lot.productId
        set action.location = lot.locationId
        set action.expirationDate = lot.expirationDate
        do ..AddAction(actions, action)
    }

    for index = 0:1:humidity.issues.%Size() - 1 {
        set issue = humidity.issues.%Get(index)
        if issue.status '= "Open" continue
        set decision = "Inspect " _ issue.zone _ ", move exposed soft goods to a dry zone, and close the issue only after a normal reading."
        set action = ..Action("humidity-" _ issue.uid, issue.severity, issue.humidity, "Humidity", issue.message, decision)
        set action.zone = issue.zone
        set action.issueUid = issue.uid
        do ..AddAction(actions, action)
    }

    set top = []
    set limit = actions.%Size()
    if limit > 10 set limit = 10
    for index = 0:1:limit - 1 do top.%Push(actions.%Get(index))
    quit top
}

ClassMethod Action(uid As %String, severity As %String, priority As %Double, category As %String, title As %String, decision As %String) As %DynamicObject [ Private ]
{
    set action = {}
    set action.uid = uid
    set action.severity = severity
    set action.priority = priority
    set action.category = category
    set action.title = title
    set action.decision = decision
    quit action
}

ClassMethod AddAction(actions As %DynamicArray, action As %DynamicObject) [ Private ]
{
    set position = actions.%Size()
    do actions.%Push(action)
    set rank = ..SeverityRank(action.severity)
    while position > 0 {
        set previous = actions.%Get(position - 1)
        set previousRank = ..SeverityRank(previous.severity)
        if previousRank < rank quit
        if previousRank = rank, previous.priority >= action.priority quit
        do actions.%Set(position, previous)
        set position = position - 1
    }
    do actions.%Set(position, action)
}

ClassMethod SeverityRank(severity As %String) As %Integer [ Private ]
{
    quit $SELECT(severity = "critical":0, severity = "high":1, severity = "medium":2, severity = "low":3, 1:4)
}

ClassMethod GetHumidity() As %Status
{
    set ret = ""
    try {
        set ret = ..WriteJSON(##class(ControlTower.Humidity).Summary(100))
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod IngestHumidity() As %Status
{
    set ret = ""
    try {
        set bodyRet = ""
        try {
            set body = ##class(%DynamicObject).%FromJSON(%request.Content)
        } catch {
            set bodyRet = ..WriteError(400, "INVALID_JSON", "Request body must be a valid JSON object.")
            quit
        }
        if bodyRet '= "" {
            set ret = bodyRet
            quit
        }
        if '$ISOBJECT(body) || 'body.%IsA("%DynamicObject") {
            set ret = ..WriteError(400, "INVALID_JSON", "Request body must be a JSON object.")
            quit
        }
        set result = ##class(ControlTower.Humidity).Ingest(body.%Get("readingId"), body.%Get("observedAt"), body.%Get("locationId"), body.%Get("zone"), body.%Get("humidity"), body.%Get("source"))
        if 'result.ok {
            set status = $SELECT(result.errorCode = "INVALID_READING":400, 1:500)
            set ret = ..WriteError(status, result.errorCode, result.error)
            quit
        }
        set ret = ..WriteJSON(result)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod ReplayHumidity() As %Status
{
    set ret = ""
    try {
        set result = ##class(ControlTower.Humidity).Replay()
        if result.ok {
            set ret = ..WriteJSON(result)
            quit
        }
        if result.failed > 0 {
            set ret = ..WriteJSON(result, 422)
            quit
        }
        set ret = ..WriteError(500, result.errorCode, result.error)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod LiveHumidity() As %Status
{
    set ret = ""
    try {
        set result = ##class(ControlTower.Humidity).Live()
        if result.ok {
            set ret = ..WriteJSON(result)
            quit
        }
        set status = $SELECT(result.errorCode = "WEATHER_ERROR":502, result.errorCode = "INVALID_READING":400, 1:500)
        set ret = ..WriteError(status, result.errorCode, result.error)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod CloseIssue() As %Status
{
    set ret = ""
    try {
        set bodyRet = ""
        try {
            set body = ##class(%DynamicObject).%FromJSON(%request.Content)
        } catch {
            set bodyRet = ..WriteError(400, "INVALID_JSON", "Request body must be a valid JSON object.")
            quit
        }
        if bodyRet '= "" {
            set ret = bodyRet
            quit
        }
        if '$ISOBJECT(body) || 'body.%IsA("%DynamicObject") {
            set ret = ..WriteError(400, "INVALID_JSON", "Request body must be a JSON object.")
            quit
        }
        set result = ##class(ControlTower.Humidity).CloseIssue(body.%Get("uid"), body.%Get("comment"))
        if result.ok {
            set ret = ..WriteJSON(result)
            quit
        }
        set status = $SELECT(result.errorCode = "INVALID_REQUEST":400, result.errorCode = "NOT_FOUND":404, 1:500)
        set ret = ..WriteError(status, result.errorCode, result.error)
        quit
    } catch ex {
        set ret = ..WriteError(500, "INTERNAL_ERROR", $SYSTEM.Status.GetErrorText(ex.AsStatus()))
    }
    quit ret
}

ClassMethod Prepare(sql As %String) As %SQL.Statement [ Private ]
{
    set statement = ##class(%SQL.Statement).%New()
    set statement.%SelectMode = 1
    set sc = statement.%Prepare(sql)
    if $$$ISERR(sc) throw ##class(%Exception.StatusException).CreateFromStatus(sc)
    quit statement
}

ClassMethod CheckRows(rows As %SQL.StatementResult) [ Private ]
{
    if rows.%SQLCODE < 0 throw ##class(%Exception.StatusException).CreateFromStatus($$$ERROR($$$GeneralError, rows.%Message))
}

ClassMethod DateNumber(value As %String) As %String [ Private ]
{
    if value = "" quit ""
    set ret = ""
    try {
        set ret = $ZDATEH($EXTRACT(value, 1, 10), 3)
        quit
    } catch {
        set ret = ""
    }
    quit ret
}

ClassMethod ISO(value As %String) As %String [ Private ]
{
    quit $TRANSLATE(value, " ", "T")
}

ClassMethod WriteJSON(payload As %DynamicObject, status As %Integer = 200) As %Status [ Private ]
{
    set %response.Status = $SELECT(status = 200:"200 OK", status = 400:"400 Bad Request", status = 404:"404 Not Found", status = 422:"422 Unprocessable Entity", status = 500:"500 Internal Server Error", status = 502:"502 Bad Gateway", 1:status)
    set %response.ContentType = "application/json; charset=UTF-8"
    set %response.CharSet = "UTF-8"
    write payload.%ToJSON()
    quit $$$OK
}

ClassMethod WriteError(status As %Integer, code As %String, message As %String) As %Status [ Private ]
{
    set payload = {}
    set payload.error = {}
    set payload.error.code = code
    set payload.error.message = message
    quit ..WriteJSON(payload, status)
}

}
