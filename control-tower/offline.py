"""Deterministic CSV snapshot and in-memory humidity operations."""

from __future__ import annotations

import copy
import csv
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from threading import RLock

SNAPSHOT = datetime(2026, 12, 11, 23, 59, 59)
LOT_CUTOFF = datetime(2027, 1, 1)
EXPIRY_WATCH_CUTOFF = datetime(2027, 1, 26)  # Exclusive; watch through 2027-01-25.
OPEN_ORDER_STATUSES = {"Open", "PartialShip"}

def parse_datetime(value):
    if isinstance(value, datetime):
        return value
    text = str(value or "").strip()
    if not text:
        raise ValueError("A date value is required")
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def number(value):
    return float(str(value or "0").strip() or 0)


def clean_number(value, digits=2):
    rounded = round(float(value), digits)
    return int(rounded) if rounded.is_integer() else rounded


def iso(value):
    return value.isoformat(timespec="seconds")


def row_id(row):
    return row.get("ID") or row.get("id") or ""


def pick(row, *names, default=""):
    for name in names:
        value = row.get(name)
        if value not in (None, ""):
            return value
    return default


def read_csv(path):
    with Path(path).open("r", encoding="utf-8-sig", newline="") as handle:
        return list(csv.DictReader(handle))


def select_next_lot(inventory, item, location, snapshot=SNAPSHOT, cutoff=LOT_CUTOFF):
    item = str(item or "").strip().upper()
    location = str(location or "").strip().upper()
    if not item or not location:
        raise ValueError("Both item and location are required")

    skipped = {"nonPositive": 0, "expired": 0, "tooSoon": 0, "invalid": 0}
    eligible = []
    considered = 0
    for row in inventory:
        if str(pick(row, "productId", "ProductId")).upper() != item:
            continue
        if str(pick(row, "siteLocationId", "LocationId")).upper() != location:
            continue
        considered += 1
        reserved = number(row.get("QuantityReserved"))
        quantity = number(row.get("Quantity")) - reserved
        if quantity <= 0:
            skipped["nonPositive"] += 1
            continue
        try:
            expiry = parse_datetime(pick(row, "expirationDate", "ExpirationDate"))
        except (TypeError, ValueError):
            skipped["invalid"] += 1
            continue
        if expiry <= snapshot:
            skipped["expired"] += 1
        elif expiry < cutoff:
            skipped["tooSoon"] += 1
        else:
            eligible.append((expiry, row_id(row), row, quantity))

    eligible.sort(key=lambda entry: (entry[0], entry[1]))
    result = {
        "item": item,
        "location": location,
        "snapshot": iso(snapshot),
        "shipByCutoff": iso(cutoff),
        "considered": considered,
        "eligibleCount": len(eligible),
        "skipped": skipped,
        "lot": None,
    }
    if not eligible:
        result["message"] = "No lot has positive stock and at least 21 days of shelf life."
        return result

    expiry, lot_id, row, quantity = eligible[0]
    result["lot"] = {
        "id": lot_id,
        "productId": pick(row, "productId", "ProductId"),
        "locationId": pick(row, "siteLocationId", "LocationId"),
        "quantity": clean_number(quantity),
        "uom": pick(row, "quantityUom", "UoM"),
        "expirationDate": iso(expiry),
        "daysToExpiry": (expiry.date() - snapshot.date()).days,
    }
    result["message"] = (
        "Earliest shippable lot: stock is positive, it is not expired, "
        "and its expiration is on or after 2027-01-01."
    )
    return result


def risk_score(on_time_percent, late_shipments, overdue_orders, average_late_hours):
    on_time = max(0.0, min(100.0, float(on_time_percent)))
    late_count = max(0, int(late_shipments))
    overdue_count = max(0, int(overdue_orders))
    late_hours = max(0.0, float(average_late_hours))
    value = (
        (100 - on_time) * 0.50
        + min(20.0, late_count * 2.0)
        + min(20.0, overdue_count * 5.0)
        + min(10.0, late_hours / 24.0 * 10.0)
    )
    return max(0, min(100, int(value + 0.5)))


def calculate_supplier_metrics(suppliers, purchase_orders, shipments, snapshot=SNAPSHOT):
    overdue = defaultdict(int)
    for order in purchase_orders:
        if pick(order, "orderStatus", "Status") not in OPEN_ORDER_STATUSES:
            continue
        requested = pick(order, "requestedDeliveryDate", "RequestedDeliveryDate")
        if requested and parse_datetime(requested) < snapshot:
            overdue[order.get("SupplierId", "")] += 1

    delivered = defaultdict(list)
    for shipment in shipments:
        if pick(shipment, "orderStatus", "Status") != "Delivered" or not pick(shipment, "deliveredDateTime", "DeliveryDate"):
            continue
        if not pick(shipment, "requestedTimeOfArrival", "RequestedDeliveryDate"):
            continue
        delivered[shipment.get("SupplierId", "")].append(shipment)

    metrics = []
    for supplier in suppliers:
        supplier_id = row_id(supplier)
        rows = delivered[supplier_id]
        late_hours = []
        on_time = 0
        for shipment in rows:
            actual = parse_datetime(pick(shipment, "deliveredDateTime", "DeliveryDate"))
            requested = parse_datetime(pick(shipment, "requestedTimeOfArrival", "RequestedDeliveryDate"))
            hours = (actual - requested).total_seconds() / 3600
            if hours > 0:
                late_hours.append(hours)
            else:
                on_time += 1
        total = len(rows)
        late = len(late_hours)
        on_time_percent = round(on_time / total * 100, 2) if total else 0.0
        average_late = round(sum(late_hours) / late, 2) if late else 0.0
        overdue_orders = overdue[supplier_id]
        score = risk_score(on_time_percent, late, overdue_orders, average_late)
        reasons = [f"{on_time_percent:.2f}% on time across {total} delivered shipments"]
        if late:
            reasons.append(f"{late} late deliveries averaging {average_late:.2f} hours")
        if overdue_orders:
            reasons.append(f"{overdue_orders} purchase orders are overdue")
        if not late and not overdue_orders:
            reasons.append("No late deliveries or overdue purchase orders")
        metrics.append(
            {
                "id": supplier_id,
                "name": supplier.get("Name", supplier_id),
                "type": supplier.get("Type", ""),
                "totalShipments": total,
                "onTimeShipments": on_time,
                "onTimePercent": on_time_percent,
                "lateShipments": late,
                "overdueOrders": overdue_orders,
                "averageLateHours": average_late,
                "risk": score,
                "reasons": reasons,
            }
        )
    return metrics


def inventory_metrics(inventory, snapshot=SNAPSHOT, watch_cutoff=EXPIRY_WATCH_CUTOFF):
    total = 0.0
    expired_quantity = 0.0
    expiring_quantity = 0.0
    at_risk_lots = []
    for row in inventory:
        quantity = number(row.get("Quantity")) - number(row.get("QuantityReserved"))
        if quantity <= 0:
            continue
        total += quantity
        expiry = parse_datetime(pick(row, "expirationDate", "ExpirationDate"))
        if expiry >= watch_cutoff:
            continue
        is_expired = expiry <= snapshot
        if is_expired:
            expired_quantity += quantity
        else:
            expiring_quantity += quantity
        at_risk_lots.append(
            {
                "id": row_id(row),
                "productId": pick(row, "productId", "ProductId"),
                "locationId": pick(row, "siteLocationId", "LocationId"),
                "quantity": clean_number(quantity),
                "uom": pick(row, "quantityUom", "UoM"),
                "expirationDate": iso(expiry),
                "expired": is_expired,
            }
        )
    at_risk_lots.sort(key=lambda lot: (lot["expirationDate"], lot["id"]))
    at_risk = expired_quantity + expiring_quantity
    return {
        "totalQuantity": clean_number(total),
        "expiredQuantity": clean_number(expired_quantity),
        "expiringQuantity": clean_number(expiring_quantity),
        "atRiskQuantity": clean_number(at_risk),
        "atRiskLotCount": len(at_risk_lots),
        "expiringInventoryPercent": round(at_risk / total * 100, 2) if total else 0.0,
        "watchCutoff": iso(watch_cutoff),
        "atRiskLots": at_risk_lots,
    }


def aggregate_sales(sales_orders, order_lines, products, customers, snapshot=SNAPSHOT):
    order_by_id = {row_id(order): order for order in sales_orders}
    customer_names = {row_id(customer): customer.get("Name", "") for customer in customers}
    product_names = {row_id(product): product.get("Name", "") for product in products}
    late_orders = []
    for order in sales_orders:
        if pick(order, "orderStatus", "Status") not in OPEN_ORDER_STATUSES:
            continue
        requested_text = pick(order, "requestedDeliveryDate", "RequestedDeliveryDate")
        if not requested_text:
            continue
        requested = parse_datetime(requested_text)
        if requested >= snapshot:
            continue
        customer_id = order.get("CustomerId", "")
        late_orders.append(
            {
                "id": row_id(order),
                "customerId": customer_id,
                "customerName": customer_names.get(customer_id, customer_id),
                "status": pick(order, "orderStatus", "Status"),
                "value": round(number(order.get("OrderValue")), 2),
                "currency": pick(order, "orderCurrency", "ValueCurrency", default="USD"),
                "requestedDeliveryDate": requested_text,
                "daysLate": (snapshot.date() - requested.date()).days,
            }
        )
    late_orders.sort(key=lambda order: (-order["daysLate"], -order["value"], order["id"]))

    revenue = defaultdict(float)
    quantities = defaultdict(float)
    revenue_orders = defaultdict(set)
    for line in order_lines:
        if str(line.get("Status", "Active")).lower() in {"cancelled", "canceled", "inactive"}:
            continue
        order = order_by_id.get(pick(line, "salesOrderId", "OrderId"))
        if not order or str(pick(order, "orderStatus", "Status")).lower() in {"cancelled", "canceled"}:
            continue
        product_id = pick(line, "productId", "ProductId")
        revenue[product_id] += number(line.get("Value"))
        quantities[product_id] += number(line.get("Quantity"))
        revenue_orders[product_id].add(pick(line, "salesOrderId", "OrderId"))
    revenue_rows = [
        {
            "productId": product_id,
            "productName": product_names.get(product_id, product_id),
            "revenue": round(value, 2),
            "quantity": clean_number(quantities[product_id]),
            "orderCount": len(revenue_orders[product_id]),
            "currency": "USD",
        }
        for product_id, value in revenue.items()
    ]
    revenue_rows.sort(key=lambda row: (-row["revenue"], row["productId"]))
    return {
        "lateOrders": late_orders,
        "lateSalesValue": round(sum(order["value"] for order in late_orders), 2),
        "revenue": revenue_rows,
        "revenueTotal": round(sum(row["revenue"] for row in revenue_rows), 2),
    }


class HumidityStore:
    def __init__(self, csv_path, snapshot=SNAPSHOT):
        self.csv_path = Path(csv_path)
        self.snapshot = snapshot
        self._source = self._load_source()
        self._readings = {}
        self._issues = {}
        self._lock = RLock()

    def _load_source(self):
        readings = []
        for row in read_csv(self.csv_path):
            timestamp = parse_datetime(row["observedAt"])
            readings.append(
                {
                    "id": row["readingId"],
                    "timestamp": iso(timestamp),
                    "zone": row["zone"],
                    "location": row["locationId"],
                    "humidity": round(number(row["humidity"]), 1),
                    "source": row["source"],
                }
            )
        readings.sort(key=lambda reading: (reading["timestamp"], reading["id"]))
        return readings

    def replay(self):
        added_readings = 0
        added_issues = 0
        with self._lock:
            for reading in self._source:
                if reading["id"] not in self._readings:
                    self._readings[reading["id"]] = copy.deepcopy(reading)
                    added_readings += 1
                if reading["humidity"] < 80:
                    continue
                uid = f"CT-HUM-{reading['id']}"
                if uid in self._issues:
                    continue
                critical = reading["humidity"] >= 90
                self._issues[uid] = {
                    "uid": uid,
                    "readingId": reading["id"],
                    "zone": reading["zone"],
                    "location": reading["location"],
                    "humidity": reading["humidity"],
                    "severity": "critical" if critical else "high",
                    "status": "Open",
                    "comment": "",
                    "createdAt": reading["timestamp"],
                    "closedAt": None,
                    "message": (
                        f"{'Critical' if critical else 'High'} humidity: "
                        f"{reading['humidity']:.1f}% RH in {reading['zone']}"
                    ),
                }
                added_issues += 1
        return self.state(added_readings, added_issues)

    def state(self, added_readings=0, added_issues=0):
        with self._lock:
            readings = sorted(
                (copy.deepcopy(row) for row in self._readings.values()),
                key=lambda row: (row["timestamp"], row["id"]),
            )
            issues = sorted(
                (copy.deepcopy(row) for row in self._issues.values()),
                key=lambda row: (row["createdAt"], row["uid"]),
                reverse=True,
            )
        return {
            "mode": "offline",
            "source": "OFFLINE REPLAY",
            "thresholds": {"warning": 80, "critical": 90},
            "zones": sorted({row["zone"] for row in readings}),
            "readings": readings,
            "issues": issues,
            "addedReadings": added_readings,
            "addedIssues": added_issues,
            "replayed": bool(readings),
        }

    def close(self, uid, comment):
        with self._lock:
            issue = self._issues.get(uid)
            if issue is None:
                raise KeyError(uid)
            already_closed = issue["status"] == "Closed"
            if not already_closed:
                issue["status"] = "Closed"
                issue["comment"] = str(comment or "").strip()[:1000]
                issue["closedAt"] = iso(self.snapshot)
            result = copy.deepcopy(issue)
        return {"issue": result, "alreadyClosed": already_closed, "humidity": self.state()}


class OfflineSnapshot:
    def __init__(self, dataset_dir, humidity_path):
        self.dataset_dir = Path(dataset_dir)
        self.snapshot = SNAPSHOT
        suppliers = self._load("suppliers.csv")
        purchase_orders = self._load("purchaseOrders.csv")
        shipments = self._load("supplyShipments.csv")
        inventory = self._load("productInventory.csv")
        sales_orders = self._load("salesOrders.csv")
        sales_lines = self._load("salesOrderLines.csv")
        products = self._load("products.csv")
        customers = self._load("customers.csv")

        self.suppliers = calculate_supplier_metrics(
            suppliers, purchase_orders, shipments, self.snapshot
        )
        self.inventory = inventory_metrics(inventory, self.snapshot, LOT_CUTOFF)
        self.sales = aggregate_sales(
            sales_orders, sales_lines, products, customers, self.snapshot
        )
        self._inventory_rows = inventory
        self.humidity = HumidityStore(humidity_path, self.snapshot)

    def _load(self, name):
        return read_csv(self.dataset_dir / name)

    def next_lot(self, item, location):
        return select_next_lot(
            self._inventory_rows, item, location, self.snapshot, LOT_CUTOFF
        )

    def _actions(self, humidity):
        actions = []

        def add(uid, severity, priority, category, title, decision, **extra):
            actions.append(
                {
                    "uid": uid,
                    "severity": severity,
                    "priority": priority,
                    "category": category,
                    "title": title,
                    "decision": decision,
                    **extra,
                }
            )

        for supplier in sorted(self.suppliers, key=lambda row: -row["risk"])[:3]:
            if supplier["risk"] <= 0:
                continue
            severity = (
                "critical" if supplier["risk"] >= 70 else "high" if supplier["risk"] >= 45 else "medium"
            )
            add(
                f"supplier-{supplier['id']}",
                severity,
                supplier["risk"],
                "Supplier",
                f"Review {supplier['name']} recovery plan",
                (
                    f"Call the supplier before noon; confirm dates for {supplier['overdueOrders']} "
                    f"overdue POs and review {supplier['lateShipments']} late deliveries."
                ),
                supplierId=supplier["id"],
                risk=supplier["risk"],
            )

        for order in self.sales["lateOrders"][:3]:
            severity = (
                "critical" if order["daysLate"] >= 14 else "high" if order["daysLate"] >= 7 else "medium"
            )
            add(
                f"sales-{order['id']}",
                severity,
                order["daysLate"] + order["value"] / 1000,
                "Customer",
                f"Recover {order['customerName']} order {order['id'][:8]}",
                (
                    f"Reconfirm the promise date and allocate available stock now; the order is "
                    f"{order['daysLate']} days late and worth ${order['value']:.2f}."
                ),
                orderId=order["id"],
                daysLate=order["daysLate"],
            )

        for lot in self.inventory["atRiskLots"][:2]:
            expired = lot["expired"]
            short_dated = parse_datetime(lot["expirationDate"]) < LOT_CUTOFF
            verb = "Quarantine" if expired else "Review" if short_dated else "Prioritize"
            if expired:
                decision = f"Block allocation and inspect {lot['quantity']} {lot['uom']} for disposal."
            elif short_dated:
                decision = (
                    f"Hold routine shipment of {lot['quantity']} {lot['uom']} and request quality review; "
                    "this lot expires inside the 21-day shipping cutoff."
                )
            else:
                decision = (
                    f"Use FEFO for {lot['quantity']} {lot['uom']} before {lot['expirationDate'][:10]}; "
                    "this lot is inside the 45-day watch window."
                )
            add(
                f"lot-{lot['id']}",
                "critical" if expired else "high",
                100 if expired else 60,
                "Inventory",
                f"{verb} {lot['productId']} lot {lot['id'][:8]}",
                decision,
                item=lot["productId"],
                location=lot["locationId"],
                expirationDate=lot["expirationDate"],
            )

        for issue in humidity["issues"]:
            if issue["status"] != "Open":
                continue
            add(
                f"humidity-{issue['uid']}",
                issue["severity"],
                issue["humidity"],
                "Humidity",
                issue["message"],
                (
                    f"Inspect {issue['zone']}, move exposed soft goods to a dry zone, "
                    "and close the issue only after a normal reading."
                ),
                zone=issue["zone"],
                issueUid=issue["uid"],
            )

        rank = {"critical": 0, "high": 1, "medium": 2, "low": 3}
        actions.sort(key=lambda action: (rank.get(action["severity"], 4), -action["priority"], action["uid"]))
        return actions[:10]

    def overview(self):
        humidity = self.humidity.state()
        delivered = sum(row["totalShipments"] for row in self.suppliers)
        on_time = sum(row["onTimeShipments"] for row in self.suppliers)
        open_issues = sum(issue["status"] == "Open" for issue in humidity["issues"])
        kpis = {
            "supplierOnTimePercent": round(on_time / delivered * 100, 2) if delivered else 0.0,
            "deliveredShipments": delivered,
            "expiringInventoryPercent": self.inventory["expiringInventoryPercent"],
            "lateSalesOrders": len(self.sales["lateOrders"]),
            "lateSalesValue": self.sales["lateSalesValue"],
            "openHumidityIssues": open_issues,
        }
        return {
            "mode": "offline",
            "snapshot": iso(self.snapshot),
            "snapshotDisplay": "Dec 11 2026",
            "source": {
                "type": "csv",
                "label": "OFFLINE SNAPSHOT",
                "detail": "Deterministic local CSV calculations; no live SCO verification.",
            },
            "kpis": kpis,
            "actions": self._actions(humidity),
            "suppliers": self.suppliers,
            "inventory": self.inventory,
            "lateOrders": self.sales["lateOrders"][:20],
            "revenue": self.sales["revenue"],
            "revenueTotal": self.sales["revenueTotal"],
            "humidity": humidity,
        }
