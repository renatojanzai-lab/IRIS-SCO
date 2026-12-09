"""Offline tests for the Control Tower; no SCO, Docker, or external network needed."""

from __future__ import annotations

import json
import re
import sys
import tempfile
import threading
import unittest
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
APP_DIR = ROOT / "control-tower"
sys.path.insert(0, str(APP_DIR))

from offline import (  # noqa: E402
    LOT_CUTOFF,
    SNAPSHOT,
    HumidityStore,
    OfflineSnapshot,
    aggregate_sales,
    calculate_supplier_metrics,
    inventory_metrics,
    risk_score,
    select_next_lot,
)
from server import Settings, make_server  # noqa: E402


class NextLotTests(unittest.TestCase):
    def test_filters_and_earliest_expiry_ordering(self):
        rows = [
            {"id": "later", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "20", "UoM": "Each", "ExpirationDate": "2027-01-10 09:00:00"},
            {"id": "cutoff", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "5", "UoM": "Each", "ExpirationDate": "2027-01-01 00:00:00"},
            {"id": "soon", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "99", "UoM": "Each", "ExpirationDate": "2026-12-31 23:59:59"},
            {"id": "expired", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "100", "UoM": "Each", "ExpirationDate": "2026-12-11 23:59:59"},
            {"id": "zero", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "0", "UoM": "Each", "ExpirationDate": "2027-01-02 00:00:00"},
            {"id": "negative", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "-2", "UoM": "Each", "ExpirationDate": "2027-01-02 00:00:00"},
            {"id": "invalid", "LocationId": "LOC-WARE-001", "ProductId": "PART003", "Quantity": "4", "UoM": "Each", "ExpirationDate": "not-a-date"},
            {"id": "other-location", "LocationId": "LOC-OTHER", "ProductId": "PART003", "Quantity": "8", "UoM": "Each", "ExpirationDate": "2027-01-01 00:00:00"},
            {"id": "other-item", "LocationId": "LOC-WARE-001", "ProductId": "PART999", "Quantity": "8", "UoM": "Each", "ExpirationDate": "2027-01-01 00:00:00"},
        ]
        result = select_next_lot(rows, "part003", "loc-ware-001")
        self.assertEqual(result["lot"]["id"], "cutoff")
        self.assertEqual(result["lot"]["daysToExpiry"], 21)
        self.assertEqual(result["eligibleCount"], 2)
        self.assertEqual(result["considered"], 7)
        self.assertEqual(
            result["skipped"],
            {"nonPositive": 2, "expired": 1, "tooSoon": 1, "invalid": 1},
        )

    def test_no_eligible_lot_and_required_parameters(self):
        rows = [
            {"id": "soon", "LocationId": "L", "ProductId": "I", "Quantity": "2", "ExpirationDate": "2026-12-20"}
        ]
        result = select_next_lot(rows, "I", "L")
        self.assertIsNone(result["lot"])
        self.assertEqual(result["skipped"]["tooSoon"], 1)
        with self.assertRaises(ValueError):
            select_next_lot(rows, "", "L")
        with self.assertRaises(ValueError):
            select_next_lot(rows, "I", "")

    def test_reserved_quantity_is_not_available(self):
        rows = [
            {"ID": "reserved", "LocationId": "L", "ProductId": "I", "Quantity": "5", "QuantityReserved": "5", "ExpirationDate": "2027-02-01"},
            {"ID": "available", "LocationId": "L", "ProductId": "I", "Quantity": "5", "QuantityReserved": "2", "ExpirationDate": "2027-02-02"},
        ]
        result = select_next_lot(rows, "I", "L")
        self.assertEqual(result["skipped"]["nonPositive"], 1)
        self.assertEqual(result["lot"]["id"], "available")
        self.assertEqual(result["lot"]["quantity"], 3)


class InventoryTests(unittest.TestCase):
    def test_45_day_watch_includes_jan_25_but_not_jan_26(self):
        rows = [
            {"ID": "expired", "ProductId": "P", "LocationId": "L", "Quantity": "10", "ExpirationDate": "2026-12-01"},
            {"ID": "watch", "ProductId": "P", "LocationId": "L", "Quantity": "5", "ExpirationDate": "2027-01-25 23:59:59"},
            {"ID": "outside", "ProductId": "P", "LocationId": "L", "Quantity": "7", "ExpirationDate": "2027-01-26"},
            {"ID": "reserved", "ProductId": "P", "LocationId": "L", "Quantity": "4", "QuantityReserved": "4", "ExpirationDate": "2027-01-20"},
        ]
        result = inventory_metrics(rows)
        self.assertEqual(result["totalQuantity"], 22)
        self.assertEqual(result["expiredQuantity"], 10)
        self.assertEqual(result["expiringQuantity"], 5)
        self.assertEqual(result["atRiskQuantity"], 15)
        self.assertEqual(result["atRiskLotCount"], 2)
        self.assertEqual(result["watchCutoff"], "2027-01-26T00:00:00")


class SupplierTests(unittest.TestCase):
    def test_supplier_kpi_and_risk_formula(self):
        suppliers = [{"ID": "SUP-X", "Name": "Example Supplier", "Type": "strategic"}]
        orders = [
            {"ID": "PO-1", "SupplierId": "SUP-X", "Status": "Open", "RequestedDeliveryDate": "2026-12-10"},
            {"ID": "PO-2", "SupplierId": "SUP-X", "Status": "Closed", "RequestedDeliveryDate": "2026-12-01"},
            {"ID": "PO-3", "SupplierId": "SUP-X", "Status": "PartialShip", "RequestedDeliveryDate": "2026-12-20"},
        ]
        shipments = [
            {"ID": "S-1", "SupplierId": "SUP-X", "Status": "Delivered", "DeliveryDate": "2026-12-02 09:00:00", "RequestedDeliveryDate": "2026-12-01 09:00:00"},
            {"ID": "S-2", "SupplierId": "SUP-X", "Status": "Delivered", "DeliveryDate": "2026-12-03 08:00:00", "RequestedDeliveryDate": "2026-12-03 09:00:00"},
            {"ID": "S-3", "SupplierId": "SUP-X", "Status": "Delivered", "DeliveryDate": "2026-12-04 09:00:00", "RequestedDeliveryDate": "2026-12-04 09:00:00"},
            {"ID": "S-4", "SupplierId": "SUP-X", "Status": "Shipped", "DeliveryDate": "", "RequestedDeliveryDate": "2026-12-01 09:00:00"},
        ]
        row = calculate_supplier_metrics(suppliers, orders, shipments)[0]
        self.assertEqual(row["totalShipments"], 3)
        self.assertEqual(row["onTimeShipments"], 2)
        self.assertEqual(row["lateShipments"], 1)
        self.assertEqual(row["overdueOrders"], 1)
        self.assertEqual(row["averageLateHours"], 24)
        self.assertAlmostEqual(row["onTimePercent"], 66.67)
        expected = int(
            (100 - 66.67) * 0.50
            + min(20, 1 * 2)
            + min(20, 1 * 5)
            + min(10, 24 / 24 * 10)
            + 0.5
        )
        self.assertEqual(row["risk"], expected)
        self.assertTrue(any("overdue" in reason for reason in row["reasons"]))

    def test_risk_is_bounded(self):
        self.assertEqual(risk_score(0, 100, 100, 1000), 100)
        self.assertEqual(risk_score(100, 0, 0, 0), 0)


class HumidityTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        path = Path(self.temp_dir.name) / "readings.csv"
        path.write_text(
            "readingId,observedAt,locationId,zone,humidity,source\n"
            "R-001,2026-12-11 07:00:00,LOC-WARE-001,Dock,79.9,CSV Replay\n"
            "R-002,2026-12-11 08:00:00,LOC-WARE-001,Dock,80,CSV Replay\n"
            "R-003,2026-12-11 09:00:00,LOC-WARE-001,Packing,90,CSV Replay\n"
            "R-004,2026-12-11 10:00:00,LOC-WARE-001,Mezzanine,72,CSV Replay\n",
            encoding="ascii",
        )
        self.store = HumidityStore(path)

    def tearDown(self):
        self.temp_dir.cleanup()

    def test_thresholds_replay_idempotency_and_close(self):
        first = self.store.replay()
        self.assertEqual(first["addedReadings"], 4)
        self.assertEqual(first["addedIssues"], 2)
        self.assertEqual(len(first["readings"]), 4)
        self.assertEqual(
            {issue["readingId"]: issue["severity"] for issue in first["issues"]},
            {"R-002": "high", "R-003": "critical"},
        )

        second = self.store.replay()
        self.assertEqual(second["addedReadings"], 0)
        self.assertEqual(second["addedIssues"], 0)
        self.assertEqual(len(second["issues"]), 2)

        closed = self.store.close("CT-HUM-R-002", "Dock inspected and reading normalized")
        self.assertEqual(closed["issue"]["status"], "Closed")
        self.assertFalse(closed["alreadyClosed"])
        repeated = self.store.close("CT-HUM-R-002", "A different comment")
        self.assertTrue(repeated["alreadyClosed"])
        self.assertEqual(repeated["issue"]["comment"], "Dock inspected and reading normalized")
        after_replay = self.store.replay()
        statuses = {issue["uid"]: issue["status"] for issue in after_replay["issues"]}
        self.assertEqual(statuses["CT-HUM-R-002"], "Closed")
        self.assertEqual(statuses["CT-HUM-R-003"], "Open")
        with self.assertRaises(KeyError):
            self.store.close("ISSUE-MISSING", "Not present")


class SalesTests(unittest.TestCase):
    def test_late_orders_and_revenue_aggregation(self):
        orders = [
            {"ID": "O-1", "CustomerId": "C-1", "Status": "Open", "RequestedDeliveryDate": "2026-12-01", "OrderValue": "100", "ValueCurrency": "USD"},
            {"ID": "O-2", "CustomerId": "C-1", "Status": "Closed", "RequestedDeliveryDate": "2026-11-01", "OrderValue": "200", "ValueCurrency": "USD"},
            {"ID": "O-3", "CustomerId": "C-2", "Status": "PartialShip", "RequestedDeliveryDate": "2026-12-10", "OrderValue": "50", "ValueCurrency": "USD"},
            {"ID": "O-4", "CustomerId": "C-2", "Status": "Open", "RequestedDeliveryDate": "2026-12-20", "OrderValue": "25", "ValueCurrency": "USD"},
        ]
        lines = [
            {"ID": "L-1", "OrderId": "O-1", "ProductId": "PROD-A", "Quantity": "2", "Value": "60", "Status": "Active"},
            {"ID": "L-2", "OrderId": "O-2", "ProductId": "PROD-A", "Quantity": "1", "Value": "40", "Status": "Active"},
            {"ID": "L-3", "OrderId": "O-3", "ProductId": "PROD-B", "Quantity": "1", "Value": "50", "Status": "Active"},
            {"ID": "L-4", "OrderId": "O-4", "ProductId": "PROD-B", "Quantity": "1", "Value": "25", "Status": "Active"},
            {"ID": "L-5", "OrderId": "O-2", "ProductId": "PROD-B", "Quantity": "9", "Value": "999", "Status": "Cancelled"},
        ]
        products = [{"ID": "PROD-A", "Name": "Product A"}, {"ID": "PROD-B", "Name": "Product B"}]
        customers = [{"ID": "C-1", "Name": "Customer One"}, {"ID": "C-2", "Name": "Customer Two"}]
        result = aggregate_sales(orders, lines, products, customers)
        self.assertEqual([row["id"] for row in result["lateOrders"]], ["O-1", "O-3"])
        self.assertEqual(result["lateOrders"][0]["daysLate"], 10)
        self.assertEqual(result["lateOrders"][0]["customerName"], "Customer One")
        self.assertEqual(result["lateSalesValue"], 150)
        self.assertEqual([(row["productId"], row["revenue"]) for row in result["revenue"]], [("PROD-A", 100), ("PROD-B", 75)])
        self.assertEqual(result["revenue"][0]["quantity"], 3)
        self.assertEqual(result["revenueTotal"], 175)


class OfficialSnapshotTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = OfflineSnapshot(ROOT / "dataset", ROOT / "data" / "humidity_readings.csv")

    def test_official_csvs_drive_overview_and_next_lot(self):
        overview = self.app.overview()
        delivered = sum(row["totalShipments"] for row in overview["suppliers"])
        self.assertEqual(overview["kpis"]["deliveredShipments"], delivered)
        self.assertGreater(delivered, 0)
        self.assertEqual(overview["kpis"]["lateSalesOrders"], len(self.app.sales["lateOrders"]))
        self.assertAlmostEqual(overview["revenueTotal"], sum(row["revenue"] for row in overview["revenue"]), places=2)
        self.assertEqual(overview["mode"], "offline")
        self.assertEqual(overview["source"]["label"], "OFFLINE SNAPSHOT")
        self.assertEqual(overview["actions"], sorted(
            overview["actions"],
            key=lambda action: ({"critical": 0, "high": 1, "medium": 2, "low": 3}[action["severity"]], -action["priority"], action["uid"]),
        ))

        result = self.app.next_lot("PART003", "LOC-WARE-001")
        self.assertEqual(result["lot"]["id"], "111f92ef-a269-4ef6-8e60-475015b0d418")
        self.assertEqual(result["skipped"]["tooSoon"], 5)
        self.assertGreaterEqual(result["lot"]["expirationDate"], LOT_CUTOFF.isoformat())

    def test_custom_humidity_csv_is_deterministic(self):
        first = self.app.humidity.replay()
        self.assertEqual(first["addedReadings"], 18)
        expected_issues = sum(reading["humidity"] >= 80 for reading in first["readings"])
        self.assertEqual(first["addedIssues"], expected_issues)
        self.assertGreaterEqual(sum(issue["severity"] == "critical" for issue in first["issues"]), 2)
        second = self.app.humidity.replay()
        self.assertEqual((second["addedReadings"], second["addedIssues"]), (0, 0))
        self.assertEqual(first["readings"], second["readings"])


class ProjectConfigurationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.analytics = json.loads((ROOT / "config" / "analytics.json").read_text(encoding="utf-8"))

    def test_cube_fact_numbers_and_sources(self):
        names = set()
        for cube in self.analytics["cubes"]:
            self.assertNotIn(cube["cubeName"], names)
            names.add(cube["cubeName"])
            fact_numbers = []
            for dimension in cube["dimensions"]:
                for hierarchy in dimension["hierarchies"]:
                    for level in hierarchy["levels"]:
                        fact_numbers.append(level["factNumber"])
                        self.assertTrue(
                            level.get("sourceProperty")
                            or level.get("sourceExpression")
                            or level.get("timeFunction")
                        )
            self.assertEqual(len(fact_numbers), len(set(fact_numbers)))
            self.assertTrue(all(number >= 2 for number in fact_numbers))

    def test_kpi_and_dashboard_references_resolve(self):
        cubes = {cube["cubeName"] for cube in self.analytics["cubes"]}
        kpis = {kpi["name"] for kpi in self.analytics["kpis"]}
        for kpi in self.analytics["kpis"]:
            spec = kpi["deepseeKpiSpec"]
            self.assertIn(spec["cube"], cubes)
            self.assertTrue(spec["kpiConditions"])
            if spec["valueType"] == "percentage":
                self.assertTrue(spec["baseConditions"])
        self.assertEqual(self.analytics["dashboard"]["schemaVersion"], 1)
        for tile in self.analytics["dashboard"]["tiles"]:
            selection = tile["selection"]
            self.assertIn(tile["layout"]["w"], {1, 2, 3})
            self.assertIn(tile["layout"]["h"], {1, 2})
            if selection["source"] == "cube":
                self.assertIn(selection["cube"], cubes)
                self.assertTrue(selection["measures"])
            else:
                self.assertIn(selection["kpi"], kpis)

    def test_ipm_manifest_and_rest_route_handlers(self):
        ET.parse(ROOT / "module.xml")
        source = (ROOT / "src" / "cls" / "ControlTower" / "API.cls").read_text(encoding="ascii")
        calls = re.findall(r'<Route [^>]*Call="([A-Za-z]+)"', source)
        self.assertEqual(len(calls), 9)
        for call in calls:
            self.assertRegex(source, rf"ClassMethod\s+{call}\s*\(")


class HTTPTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        settings = Settings(
            mode="offline",
            port=0,
            sco_url="http://unused",
            namespace="SC",
            user="unused",
            password="unused",
            dataset_dir=ROOT / "dataset",
            humidity_file=ROOT / "data" / "humidity_readings.csv",
        )
        cls.server = make_server(settings, host="127.0.0.1")
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base = f"http://127.0.0.1:{cls.server.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def get_json(self, path):
        with urlopen(f"{self.base}{path}", timeout=5) as response:
            return response.status, json.loads(response.read().decode("utf-8"))

    def post_json(self, path, payload):
        request = Request(
            f"{self.base}{path}",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urlopen(request, timeout=5) as response:
            return response.status, json.loads(response.read().decode("utf-8"))

    def test_humidity_replay_and_close_over_http(self):
        status, first = self.post_json("/api/humidity/replay", {})
        self.assertEqual(status, 200)
        self.assertEqual((first["addedReadings"], first["addedIssues"]), (18, 8))
        _, second = self.post_json("/api/humidity/replay", {})
        self.assertEqual((second["addedReadings"], second["addedIssues"]), (0, 0))

        uid = "CT-HUM-HUM-20261211-006"
        _, closed = self.post_json(
            "/api/issues/close", {"uid": uid, "comment": "Zone inspected and normalized"}
        )
        self.assertFalse(closed["alreadyClosed"])
        self.assertEqual(closed["issue"]["status"], "Closed")
        _, repeated = self.post_json(
            "/api/issues/close", {"uid": uid, "comment": "Do not overwrite the audit note"}
        )
        self.assertTrue(repeated["alreadyClosed"])
        self.assertEqual(repeated["issue"]["comment"], "Zone inspected and normalized")
        _, overview = self.get_json("/api/overview")
        self.assertEqual(overview["kpis"]["openHumidityIssues"], 7)

    def test_static_page_and_health(self):
        with urlopen(f"{self.base}/", timeout=5) as response:
            html = response.read().decode("ascii")
            self.assertEqual(response.status, 200)
            self.assertIn("text/html", response.headers["Content-Type"])
        self.assertIn("CrunchCo Monday Control Tower", html)
        self.assertIn("OFFLINE SNAPSHOT", html)
        status, health = self.get_json("/api/health")
        self.assertEqual(status, 200)
        self.assertEqual(health["status"], "ok")
        self.assertEqual(health["mode"], "offline")
        self.assertEqual(health["upstream"]["status"], "not-used")

    def test_next_lot_endpoint_and_json_404(self):
        status, result = self.get_json("/api/next-lot?item=PART003&location=LOC-WARE-001")
        self.assertEqual(status, 200)
        self.assertEqual(result["lot"]["productId"], "PART003")
        with self.assertRaises(HTTPError) as caught:
            urlopen(f"{self.base}/not-found", timeout=5)
        self.assertEqual(caught.exception.code, 404)
        payload = json.loads(caught.exception.read().decode("utf-8"))
        self.assertEqual(payload["error"]["code"], "NOT_FOUND")


if __name__ == "__main__":
    unittest.main()
