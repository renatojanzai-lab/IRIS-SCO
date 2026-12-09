Class ControlTower.Rules
{

ClassMethod SupplierDeliveryStatus(requestedTimeOfArrival As %String, actualTimeOfArrival As %String) As %String
{
    set requested = ..DateTimeNumber(requestedTimeOfArrival)
    set actual = ..DateTimeNumber(actualTimeOfArrival)
    if requested = "" quit "Pending"
    if actual = "" quit "Pending"
    if actual > requested quit "Late"
    quit "OnTime"
}

ClassMethod ExpiryStatus(expirationDate As %String) As %String
{
    set expiration = ..DateNumber(expirationDate)
    if expiration = "" quit "Unknown"
    if expiration <= ##class(ControlTower.Parameters).SnapshotHorolog() quit "Expired"
    if expiration <= ##class(ControlTower.Parameters).ExpiryWatchHorolog() quit "Expiring"
    quit "Good"
}

ClassMethod LateSalesOrderStatus(orderStatus As %String, requestedDeliveryDate As %String) As %String
{
    if orderStatus '= "Open", orderStatus '= "PartialShip" quit "Current"
    set requested = ..DateNumber(requestedDeliveryDate)
    if requested = "" quit "Current"
    if requested < ##class(ControlTower.Parameters).SnapshotHorolog() quit "Late"
    quit "Current"
}

ClassMethod SupplierDeliveryPopulation(requestedTimeOfArrival As %String, actualTimeOfArrival As %String) As %String
{
    if ..DateTimeNumber(requestedTimeOfArrival) = "" quit "Unrated"
    if ..DateTimeNumber(actualTimeOfArrival) = "" quit "Unrated"
    quit "Rated"
}

ClassMethod ExpiryRiskStatus(expirationDate As %String) As %String
{
    set expiration = ..DateNumber(expirationDate)
    if expiration = "" quit "Unknown"
    if expiration <= ##class(ControlTower.Parameters).ExpiryWatchHorolog() quit "AtRisk"
    quit "Current"
}

ClassMethod StockPopulation(quantity As %Double, quantityReserved As %Double) As %String
{
    if quantity - quantityReserved > 0 quit "Stocked"
    quit "Empty"
}

ClassMethod HumidityAlertStatus(humidity As %Double) As %String
{
    if humidity >= ##class(ControlTower.Parameters).HumidityThreshold() quit "Alert"
    quit "Normal"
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

ClassMethod DateTimeNumber(value As %String) As %String [ Private ]
{
    if value = "" quit ""
    set value = $TRANSLATE(value, "T", " ")
    if $EXTRACT(value, *) = "Z" set value = $EXTRACT(value, 1, * - 1)
    set ret = ""
    try {
        set ret = $ZDATETIMEH(value, 3)
        quit
    } catch {
        set ret = ""
    }
    quit ret
}

}
