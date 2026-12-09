#!/usr/bin/env python3
"""One-shot Control Tower installer using only the Python standard library."""

from __future__ import annotations

import argparse
import base64
import json
import os
import socket
import sys
import time
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parent
ANALYTICS_FILE = ROOT / "config" / "analytics.json"
EXPECTED_PART003_LOT = "111f92ef-a269-4ef6-8e60-475015b0d418"


class InstallError(RuntimeError):
    pass


class HTTPClient:
    def __init__(self, base_url: str, headers: dict[str, str] | None = None):
        self.base_url = base_url.rstrip("/")
        self.headers = {"Accept": "application/json", **(headers or {})}

    def request(
        self,
        method: str,
        path: str,
        payload: Any = None,
        timeout: int = 180,
    ) -> tuple[int, Any]:
        data = None
        headers = dict(self.headers)
        if payload is not None:
            data = json.dumps(payload, separators=(",", ":")).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = Request(
            f"{self.base_url}{path}", data=data, headers=headers, method=method
        )
        try:
            with urlopen(request, timeout=timeout) as response:
                return response.status, decode_response(response.read())
        except HTTPError as exc:
            return exc.code, decode_response(exc.read())
        except (URLError, TimeoutError, OSError) as exc:
            raise ConnectionError(str(exc)) from exc


def decode_response(raw: bytes) -> Any:
    if not raw:
        return {}
    text = raw.decode("utf-8", errors="replace")
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        return {"raw": text[:2000]}


def basic_header(user: str, password: str) -> str:
    token = base64.b64encode(f"{user}:{password}".encode("utf-8")).decode("ascii")
    return f"Basic {token}"


def short_payload(payload: Any) -> str:
    return json.dumps(payload, ensure_ascii=True)[:1800]


def expect(
    label: str,
    response: tuple[int, Any],
    allowed: tuple[int, ...] = (200, 201),
) -> Any:
    status, payload = response
    if status not in allowed:
        raise InstallError(f"{label} returned HTTP {status}: {short_payload(payload)}")
    if isinstance(payload, dict) and payload.get("error"):
        raise InstallError(f"{label} returned an error: {short_payload(payload)}")
    return payload


def wait_for_services(
    workbench: HTTPClient,
    atelier: HTTPClient,
    host: str,
    web_port: int,
    superserver_port: int,
    namespace: str,
) -> dict[str, Any]:
    deadline = time.monotonic() + int(os.getenv("INSTALL_WAIT_SECONDS", "300"))
    last_error = "services have not answered yet"
    while time.monotonic() < deadline:
        try:
            for port in (web_port, superserver_port):
                with socket.create_connection((host, port), timeout=5):
                    pass
            config = expect("Workbench configuration", workbench.request("GET", "/config.json"), (200,))
            status, _ = atelier.request(
                "GET", f"/api/atelier/v1/{quote(namespace)}/doc/ControlTower.Parameters.cls"
            )
            if status in (200, 404):
                print("[ok] SCO and Workbench are reachable", flush=True)
                return config
            if status in (401, 403):
                raise InstallError(f"SCO rejected the configured credentials (HTTP {status})")
            last_error = f"Atelier returned HTTP {status}"
        except (ConnectionError, InstallError) as exc:
            if isinstance(exc, InstallError) and "rejected" in str(exc):
                raise
            last_error = str(exc)
        time.sleep(3)
    raise InstallError(f"Services did not become ready: {last_error}")


def wait_for_rest(iris: HTTPClient) -> None:
    deadline = time.monotonic() + 90
    last = ""
    while time.monotonic() < deadline:
        try:
            status, payload = iris.request("GET", "/controltower/api/health", timeout=15)
            if status == 200 and isinstance(payload, dict) and payload.get("status") == "ok":
                print(f"[ok] Control Tower REST is live in {payload.get('namespace')}", flush=True)
                return
            last = f"HTTP {status}: {short_payload(payload)}"
        except ConnectionError as exc:
            last = str(exc)
        time.sleep(2)
    raise InstallError(f"Control Tower REST did not become ready: {last}")


def load_dataset(workbench: HTTPClient) -> None:
    payload = expect(
        "CrunchCo data load",
        workbench.request(
            "POST", "/api/sample-data/load", {"folder": "CrunchCo"}, timeout=620
        ),
        (200,),
    )
    if not isinstance(payload, dict) or not payload.get("ok") or not payload.get("tables"):
        raise InstallError(f"Data load was not successful: {short_payload(payload)}")
    if payload.get("totalOrphanRows", 0):
        raise InstallError(f"Data load produced orphan rows: {short_payload(payload)}")
    print(
        f"[ok] Dataset: {payload.get('totalRows', 0)} added, "
        f"{payload.get('totalSkippedRows', 0)} already present",
        flush=True,
    )
    if payload.get("totalIgnoredHeaders", 0):
        print(f"[warn] Ignored CSV headers: {payload['totalIgnoredHeaders']}", flush=True)


def replay_humidity(iris: HTTPClient) -> None:
    payload = expect(
        "Humidity replay",
        iris.request("POST", "/controltower/api/humidity/replay", {}, timeout=120),
        (200,),
    )
    readings = payload.get("readings") if isinstance(payload, dict) else None
    if not isinstance(readings, list) or len(readings) < 18:
        raise InstallError(f"Humidity replay did not expose the 18 custom readings: {short_payload(payload)}")
    if payload.get("thresholds") != {"warning": 80, "critical": 90}:
        raise InstallError(f"Humidity thresholds differ from the contract: {short_payload(payload)}")
    print(
        f"[ok] Humidity: {payload.get('addedReadings', 0)} new readings, "
        f"{payload.get('addedIssues', 0)} new issues",
        flush=True,
    )


def build_cubes(workbench: HTTPClient, cubes: list[dict[str, Any]]) -> None:
    for cube in cubes:
        name = cube["cubeName"]
        payload = expect(
            f"Cube {name}",
            workbench.request("POST", "/api/cubes/build", {"definition": cube}, timeout=300),
            (200,),
        )
        state = payload.get("status") if isinstance(payload, dict) else None
        if state and state != "built":
            raise InstallError(f"Cube {name} did not reach built state: {short_payload(payload)}")
        fact_count = payload.get("factCount", "unknown") if isinstance(payload, dict) else "unknown"
        print(f"[ok] Cube {name}: built, facts={fact_count}", flush=True)


def upsert_kpis(workbench: HTTPClient, kpis: list[dict[str, Any]]) -> None:
    for kpi in kpis:
        name = kpi["name"]
        path = f"/api/scbi/v1/kpi/definitions/{quote(name)}"
        status, _ = workbench.request("GET", path)
        if status == 200:
            expect(f"KPI update {name}", workbench.request("PUT", path, kpi), (200, 201))
        elif status == 404:
            expect(
                f"KPI create {name}",
                workbench.request("POST", "/api/scbi/v1/kpi/definitions", kpi),
                (200, 201),
            )
        else:
            raise InstallError(f"KPI lookup {name} returned HTTP {status}")
        print(f"[ok] KPI {name}: saved", flush=True)


def install_dashboard(workbench: HTTPClient, dashboard: dict[str, Any]) -> None:
    expect(
        "Native dashboard",
        workbench.request("PUT", "/api/dashboard/layout", {"config": dashboard}),
        (200,),
    )
    print(f"[ok] Native dashboard: {len(dashboard['tiles'])} tiles saved", flush=True)


def verify_next_lot(iris: HTTPClient) -> None:
    payload = expect(
        "Next-lot verification",
        iris.request(
            "GET", "/controltower/api/next-lot?item=PART003&location=LOC-WARE-001"
        ),
        (200,),
    )
    lot = payload.get("lot") if isinstance(payload, dict) else None
    if not isinstance(lot, dict) or lot.get("id") != EXPECTED_PART003_LOT:
        raise InstallError(f"Unexpected PART003 next lot: {short_payload(payload)}")
    if payload.get("shipByCutoff") != "2027-01-01T00:00:00":
        raise InstallError(f"Unexpected next-lot cutoff: {short_payload(payload)}")
    print(f"[ok] Next-lot API: {EXPECTED_PART003_LOT}", flush=True)


def verify_native_charts(workbench: HTTPClient, dashboard: dict[str, Any]) -> None:
    for tile in dashboard["tiles"]:
        payload = expect(
            f"Native chart {tile['id']}",
            workbench.request("POST", "/api/dashboard/chart-data", tile["selection"]),
            (200,),
        )
        if not isinstance(payload, dict) or not isinstance(payload.get("series"), list):
            raise InstallError(f"Native chart {tile['id']} returned no series: {short_payload(payload)}")
    print(f"[ok] Native chart-data: {len(dashboard['tiles'])} tiles answered", flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Install Monday Control Tower")
    parser.add_argument("--wait", action="store_true", help="Only wait for SCO and Workbench")
    args = parser.parse_args()

    namespace = os.getenv("SCO_NAMESPACE", "SC")
    host = os.getenv("SCO_HOST", "sco")
    web_port = int(os.getenv("SCO_WEB_PORT", "52773"))
    superserver_port = int(os.getenv("SCO_SUPERSERVER_PORT", "1972"))
    user = os.getenv("SCO_USER", "SuperUser")
    password = os.getenv("SCO_PASSWORD", "SYS")
    workbench = HTTPClient(os.getenv("WORKBENCH_URL", "http://workbench:3000"))
    atelier = HTTPClient(
        os.getenv("SCO_ATELIER_URL", f"http://{host}:{web_port}"),
        {"Authorization": basic_header(user, password)},
    )
    iris = HTTPClient(
        os.getenv("SCO_URL", "http://webgateway"),
        {"Authorization": basic_header(user, password)},
    )

    try:
        config = wait_for_services(
            workbench, atelier, host, web_port, superserver_port, namespace
        )
        token = config.get("apiToken")
        if not isinstance(token, str) or not token:
            raise InstallError("Workbench /config.json did not provide apiToken")
        workbench.headers["Authorization"] = f"Bearer {token}"
        if args.wait:
            return 0

        wait_for_rest(iris)
        analytics = json.loads(ANALYTICS_FILE.read_text(encoding="utf-8"))
        load_dataset(workbench)
        replay_humidity(iris)
        build_cubes(workbench, analytics["cubes"])
        upsert_kpis(workbench, analytics["kpis"])
        install_dashboard(workbench, analytics["dashboard"])
        verify_next_lot(iris)
        verify_native_charts(workbench, analytics["dashboard"])
        print("[done] Monday Control Tower installation and live checks passed", flush=True)
        return 0
    except (InstallError, ConnectionError, KeyError, ValueError, json.JSONDecodeError) as exc:
        print(f"[failed] {exc}", file=sys.stderr, flush=True)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
