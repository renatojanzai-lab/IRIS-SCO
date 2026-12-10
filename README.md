# Monday Control Tower

> **TL;DR:** A Monday-morning decision center for CrunchCo, built on InterSystems Supply Chain Orchestrator 2026.1. It combines native Analytics Cubes, Business KPIs, a Workbench Dashboard, an IRIS REST next-lot API, humidity-driven SCO Issues, Embedded Python supplier risk scoring, and an original responsive operations console. One setup command loads the data, installs the IPM module, builds the analytics, and verifies the live application. A clearly labelled CSV mode supports deterministic offline demonstrations.

## Contest coverage

| Contest task | Implementation |
|---|---|
| Supplier Performance KPI | `CTSupplierDelivery` cube, `CTSupplierOnTime` native percentage KPI, supplier drill-down, and an Embedded Python risk score using shipments plus overdue purchase orders. |
| Next-Expiring Lot API | `GET /controltower/api/next-lot` selects the earliest eligible lot with positive available stock, no expiration, and at least 21 days of remaining shelf life. |
| Humidity Alerts | Open-Meteo ingestion through Embedded Python, deterministic CSV integration, native humidity KPI/cube, threshold-based `SC.Data.Issue` creation, and audited issue closure. |
| Warehouse Dashboard | Six native Workbench tiles plus the Monday Control Tower console for prioritized decisions and workflows. |

All core calculations use the official **December 11, 2026** snapshot. The offline mode always identifies itself as `OFFLINE SNAPSHOT`; it never pretends to be a live SCO connection.

## What Sam sees on Monday

1. A ranked action queue ordered by severity and business impact.
2. Supplier on-time percentage, late deliveries, overdue POs, and explainable risk reasons.
3. Expired and 45-day expiring inventory, with direct hand-off to the next-lot picker.
4. Late customer orders and requested-value exposure.
5. Humidity trends by warehouse zone, threshold Issues, and a close-with-comment workflow.
6. Revenue and units by product.

The custom console enhances, but does not replace, the required native SCO Cube/KPI/Dashboard implementation.

## Architecture

```text
Browser
  |-- Monday Control Tower (HTML/CSS/JS, no external assets)
  |     `-- Python service :8080
  |           |-- live: server-side authenticated proxy
  |           `-- offline: deterministic official CSV calculations
  |
  `-- SCO Workbench :3000
        `-- Native Dashboard -> Business KPIs -> Analytics Cubes

WebGateway :52773
  `-- /controltower/api -> ControlTower.API (IRIS REST)
        |-- SC_Data supply chain tables
        |-- ControlTower.HumidityReading
        |-- SC.Data.Issue
        `-- Embedded Python: risk scoring and Open-Meteo
```

Docker Compose starts the official SCO Community and WebGateway images, the official Workbench, a one-shot installer, and the Control Tower. SCO credentials remain on the server side of the custom UI proxy.

## Quick start

### Prerequisites

- Docker Desktop or Docker Engine with Compose v2.
- Git, used only to fetch the official SCO setup and Workbench when they are absent.
- Available host ports `1972`, `52773`, `3000`, and `8080`.
- Default local credentials: `SuperUser` / `SYS`, namespace `SC`. Override them in `.env` using [.env.example](.env.example) for a non-default instance.

### Windows

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

### Linux or macOS

```bash
bash setup.sh
```

The setup performs these steps without manual Workbench clicks:

1. Starts SCO, WebGateway, and Workbench.
2. Waits for the SuperServer and Atelier endpoints.
3. Runs `zpm "load /external/controltower -verbose"` to compile the classes, activate the IPM module, and register the REST application.
4. Loads the official CrunchCo CSVs idempotently through the Workbench data-integration API.
5. Replays the custom humidity dataset and creates threshold Issues.
6. Builds five Cubes, upserts four Business KPIs, and saves the six-tile native Dashboard.
7. Verifies the REST health endpoint, the deterministic PART003 lot result, and every native Dashboard tile through the real chart-data API.
8. Starts the Control Tower.
<img width="3200" height="2000" alt="control-tower" src="https://github.com/user-attachments/assets/c85f520e-1818-44c8-b00a-426dfdf87588" />

Open:

- Monday Control Tower: <http://localhost:8080>
- Native Workbench Dashboard: <http://localhost:3000/workbench?view=dashboard>
- SCO Workbench: <http://localhost:3000>
- Management Portal: <http://localhost:52773/csp/sys/%25CSP.Portal.Home.zen>
  <img width="3132" height="7372" alt="MondayControlTower" src="https://github.com/user-attachments/assets/22143783-02e1-4ef4-9d5d-b2c4171bb94b" />

Re-running setup is safe: existing data rows, readings, and Issues are preserved; analytics definitions are rebuilt or updated. Stop the services with `docker compose down`. Named volumes preserve SCO and Workbench data.
<img width="3456" height="2160" alt="workbench-dashboard" src="https://github.com/user-attachments/assets/ead703bc-970a-4541-aaf1-93c55fb5f84b" />

## Offline demonstration

Offline mode needs no running SCO, WebGateway, Workbench, weather service, Node.js, or Python package installation. Initial Docker image pulls/builds still require their normal image availability.

```powershell
.\setup.ps1 -Offline
```

```bash
bash setup.sh --offline
```

Or run directly with a local Python 3 interpreter:

```powershell
py control-tower\server.py --mode offline --port 8080
```

The offline service reads the official CSVs and the custom humidity CSV, computes the same business rules in memory, and displays a persistent `OFFLINE SNAPSHOT` banner. Live weather is deliberately disabled in this mode. Replay and Issue closure remain demonstrable without changing the source CSVs.

## 

1. **Orientation:** Open the Control Tower and point out the snapshot, four KPIs, and the prioritized queue.
2. **Supplier recovery:** Filter the highest-risk supplier and explain the on-time, late-shipment, overdue-PO, and average-lateness evidence.
3. **FEFO decision:** Use an inventory action to populate the next-lot picker. Show the selected lot, 21-day cutoff, eligible count, and skip reasons.
4. **Humidity closed loop:** Replay the 18-reading dataset, review warning/critical zones, and close one Issue with a resolution comment. Replay again to show that no duplicate readings or Issues appear.
5. **Native SCO proof:** Open the Workbench Dashboard and show supplier KPI drill-down, inventory risk, late sales orders, humidity alerts, product revenue, and stock by expiry status.

For live weather, click **Read live**. The app calls Open-Meteo for the Harrisburg warehouse coordinates and labels that source. A weather/network error is returned explicitly; it is never replaced with a fabricated live success.

## Business rules

### Next lot

- Available quantity is `quantity - quantityReserved`; it must be greater than zero.
- Lots expiring on or before `2026-12-11` are excluded as expired.
- Lots expiring before `2027-01-01` are excluded because they cannot satisfy the three-week shipping floor.
- `2027-01-01` itself is eligible.
- The earliest remaining expiration is selected, with lot UID as a deterministic tie-breaker.
- The response includes considered/eligible counts and non-positive, expired, too-soon, and invalid-date skip counts.

For PART003 at LOC-WARE-001, the expected lot is `111f92ef-a269-4ef6-8e60-475015b0d418`, with 2,960 Each available and expiration `2027-01-11T14:26:00`.

### Inventory watch

The dashboard uses a separate **45-day observation window**, through `2027-01-25`, for expired and expiring stock. This is intentionally broader than the 21-day shipping exclusion used by the next-lot API. The `watchCutoff` value is the exclusive boundary `2027-01-26T00:00:00`.

### Supplier risk

Embedded Python calculates a bounded 0-100 score:

- 50 points: delivery-performance component, `(100 - onTimePercent) * 0.50`.
- 20 points: late-shipment component, two points per late shipment.
- 20 points: overdue-order component, five points per overdue open/partial PO.
- 10 points: average late hours, scaled at 24 hours.

The rounded score is capped at 100. Bands are Low (`<25`), Moderate (`<50`), High (`<75`), and Critical (`>=75`). Reasons are returned with every score so the queue is explainable rather than a black box.

### Humidity

- Warning threshold: 80% RH.
- Critical threshold: 90% RH.
- Every reading has a unique `readingId` and is persisted once.
- Threshold readings create deterministic `CT-HUM-<readingId>` Issue UIDs.
- Replays preserve closed Issues and their original resolution comments.
- Closing an already closed Issue is idempotent and does not overwrite its audit note.

## Native analytics

Definitions are versioned in [config/analytics.json](config/analytics.json).

| Artifact | Names |
|---|---|
| Cubes | `CTSupplierDelivery`, `CTInventoryExpiry`, `CTLateSalesOrders`, `CTProductRevenue`, `CTHumidity` |
| Business KPIs | `CTSupplierOnTime`, `CTInventoryAtRisk`, `CTLateSalesOrders`, `CTHumidityAlerts` |
| Dashboard | Supplier on-time, inventory at risk, late sales, humidity alerts, revenue by product, and available stock by expiry status |

Computed cube levels call `ControlTower.Rules`, keeping the REST and BI definitions aligned. Percentage KPIs use explicit population conditions so pending shipments and zero-stock rows do not distort their denominators.

## REST API

Direct IRIS endpoints use HTTP Basic authentication. The custom browser service exposes equivalent `/api/*` endpoints without putting SCO credentials in browser code.

### Select the next lot

```bash
curl -u SuperUser:SYS \
  "http://localhost:52773/controltower/api/next-lot?item=PART003&location=LOC-WARE-001"
```

Abbreviated response:

```json
{
  "item": "PART003",
  "location": "LOC-WARE-001",
  "snapshot": "2026-12-11T23:59:59",
  "shipByCutoff": "2027-01-01T00:00:00",
  "considered": 8,
  "eligibleCount": 3,
  "skipped": {"nonPositive": 0, "expired": 0, "tooSoon": 5, "invalid": 0},
  "lot": {
    "id": "111f92ef-a269-4ef6-8e60-475015b0d418",
    "productId": "PART003",
    "locationId": "LOC-WARE-001",
    "quantity": 2960,
    "uom": "Each",
    "expirationDate": "2027-01-11T14:26:00",
    "daysToExpiry": 31
  }
}
```

### Other endpoints

| Method | Path | Purpose |
|---|---|---|
| GET | `/controltower/api/health` | SCO/IRIS health and snapshot. |
| GET | `/controltower/api/overview` | Shared UI overview contract. |
| GET | `/controltower/api/supplier-performance` | Supplier KPI and risk details. |
| GET | `/controltower/api/humidity` | Readings, zones, thresholds, and all humidity Issues. |
| POST | `/controltower/api/humidity/ingest` | Ingest one JSON reading. |
| POST | `/controltower/api/humidity/replay` | Idempotently load `/external/controltower-data/humidity_readings.csv`. |
| POST | `/controltower/api/humidity/live` | Read current Open-Meteo humidity. |
| POST | `/controltower/api/issues/close` | Close a humidity Issue with `uid` and `comment`. |

Example replay and closure:

```bash
curl -u SuperUser:SYS -X POST \
  http://localhost:52773/controltower/api/humidity/replay

curl -u SuperUser:SYS -X POST \
  -H "Content-Type: application/json" \
  -d '{"uid":"CT-HUM-HUM-20261211-006","comment":"Inspected Mezzanine and verified a normal follow-up reading"}' \
  http://localhost:52773/controltower/api/issues/close
```

## Custom humidity dataset

[data/humidity_readings.csv](data/humidity_readings.csv) contains 18 original, deterministic readings across Dock, Packing, and Mezzanine. It includes normal values, exact threshold behavior in tests, eight warning/critical readings, and at least two critical readings. Its schema is:

```text
readingId,observedAt,locationId,zone,humidity,source
```

The same file drives IRIS integration and the offline replay.

## Tests and verification boundary

Run the standard-library test suite:

```bash
python -m unittest discover -s tests -v
```

On Windows with the `py` launcher:

```powershell
py -m unittest discover -s tests -v
```

Current offline result: **16 tests passed**. Coverage includes next-lot boundaries and reserved stock, the 45-day watch cutoff, supplier KPI/risk behavior, sales aggregation, humidity replay/closure idempotency over both the store and HTTP API, static and error responses, Cube fact numbers, KPI/Dashboard references, the IPM manifest, and REST route handlers.

**Verification boundary:** Docker and Node.js were unavailable in the authoring environment, so ObjectScript compilation, IPM activation, live SQL, Cube/KPI construction, and Open-Meteo were not executed there. Offline tests are not represented as live SCO validation. The setup installer is designed to perform those live checks on the target Docker host and stops with a non-zero exit code if a required check fails. Run it and retain its output before final contest submission.

## Technology bonus checklist

The table records provided artifacts, not guaranteed points. InterSystems determines final eligibility and scoring.

| Bonus | Maximum | Evidence in this repository |
|---|---:|---|
| Custom dataset | 3 | Original 18-row humidity CSV, shared by live and offline modes. |
| Business Intelligence | 3 | Five Cubes, four Business KPIs, six native Dashboard tiles. |
| Embedded Python | 3 | Supplier risk scoring and Open-Meteo weather retrieval. |
| Docker deployment | 2 | Compose stack and Control Tower Dockerfile. |
| IPM package | 2 | `module.xml` and setup-driven `zpm load`/Activate registration. |
| First community article | 2 |  [First community article](https://community.intersystems.com/post/monday-control-tower-turning-supply-chain-orchestrator-data-monday-morning-decision-cockpit) |
| Second community article | 1 | [Second community article](https://community.intersystems.com/post/shipping-sco-application-reproducible-way-ipm-embedded-python-and-docker-compose-%E2%80%94-plus) 
| Demo video | 3 | [DEMO video](https://youtu.be/irIOo1mlP3A) |

The repository addresses the dataset, BI, Embedded Python, Docker, and IPM engineering categories. Community, survey, hosted-demo, bug-report, article, and video points require their separate official submission steps.

## Repository map

| Path | Purpose |
|---|---|
| `src/cls/ControlTower/` | REST, rules, risk scoring, humidity persistence, and Issue integration. |
| `src/install/ControlTower.Installer.cls` | REST application registration and IPM Activate hook. |
| `config/analytics.json` | Native Cube, KPI, and Dashboard definitions. |
| `control-tower/` | Python live proxy/offline service and original frontend. |
| `data/humidity_readings.csv` | Custom integration dataset. |
| `dataset/` | Official CrunchCo snapshot CSVs. |
| `install.py` | Dependency-free provisioning and live verification. |
| `tests/` | Offline unit, HTTP, and project-configuration tests. |
| `docker-compose.yml` | SCO, WebGateway, Workbench, installer, live UI, and offline profile. |

## Acknowledgements and security

This entry uses the official [SCO community setup](https://github.com/intersystems-community/sco-community-setup-example) and [SCO Workbench](https://github.com/intersystems-community/sco-workbench) as platform tooling. The `ControlTower.*` classes, analytics definitions, custom dataset, installer, offline engine, and Monday console are the contest application layer.

The default password and unencrypted local HTTP endpoints are for an isolated contest/demo environment only. Use TLS, non-default credentials, and appropriate network controls before any shared or public deployment.
