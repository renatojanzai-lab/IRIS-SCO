"""Control Tower HTTP service, static host, and authenticated SCO proxy."""

from __future__ import annotations

import argparse
import base64
import json
import mimetypes
import os
import traceback
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

from offline import OfflineSnapshot

APP_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = APP_DIR.parent
STATIC_DIR = APP_DIR / "static"
MAX_BODY_BYTES = 64 * 1024


class APIError(Exception):
    def __init__(self, status, message, code="REQUEST_ERROR"):
        super().__init__(message)
        self.status = status
        self.message = message
        self.code = code


@dataclass(frozen=True)
class Settings:
    mode: str
    port: int
    sco_url: str
    namespace: str
    user: str
    password: str
    dataset_dir: Path
    humidity_file: Path


def configured_path(value, default):
    path = Path(value or default).expanduser()
    if not path.is_absolute():
        path = APP_DIR / path
    return path.resolve()


def load_settings(args=None):
    args = args or argparse.Namespace(mode=None, port=None)
    mode = args.mode or os.getenv("CONTROL_TOWER_MODE", "live")
    if mode not in {"live", "offline"}:
        raise ValueError("CONTROL_TOWER_MODE must be live or offline")
    port = args.port if args.port is not None else int(os.getenv("PORT", "8080"))
    if not 0 <= port <= 65535:
        raise ValueError("PORT must be between 0 and 65535")
    return Settings(
        mode=mode,
        port=port,
        sco_url=os.getenv("SCO_URL", "http://webgateway").rstrip("/"),
        namespace=os.getenv("SCO_NAMESPACE", "SC"),
        user=os.getenv("SCO_USER", "SuperUser"),
        password=os.getenv("SCO_PASSWORD", "SYS"),
        dataset_dir=configured_path(os.getenv("DATASET_DIR"), "../dataset"),
        humidity_file=configured_path(
            os.getenv("HUMIDITY_FILE"), str(PROJECT_ROOT / "data" / "humidity_readings.csv")
        ),
    )


class UpstreamClient:
    def __init__(self, settings):
        self.root = f"{settings.sco_url}/controltower/api"
        self.namespace = settings.namespace
        token = base64.b64encode(
            f"{settings.user}:{settings.password}".encode("utf-8")
        ).decode("ascii")
        self.headers = {
            "Accept": "application/json",
            "Authorization": f"Basic {token}",
            "X-SCO-Namespace": settings.namespace,
        }

    def request(self, method, path, query=None, payload=None):
        url = f"{self.root}{path}"
        if query:
            url = f"{url}?{urlencode(query)}"
        data = None
        headers = dict(self.headers)
        if payload is not None:
            data = json.dumps(payload, separators=(",", ":")).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = Request(url, data=data, headers=headers, method=method)
        try:
            with urlopen(request, timeout=10) as response:
                raw = response.read(MAX_BODY_BYTES * 16 + 1)
                if len(raw) > MAX_BODY_BYTES * 16:
                    raise APIError(502, "SCO response exceeded the proxy size limit.", "UPSTREAM_SIZE")
                try:
                    return json.loads(raw.decode("utf-8"))
                except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                    raise APIError(502, "SCO returned an invalid JSON response.", "UPSTREAM_JSON") from exc
        except HTTPError as exc:
            raise APIError(
                exc.code,
                f"SCO returned HTTP {exc.code}; upstream details were not forwarded.",
                "UPSTREAM_HTTP_ERROR",
            ) from exc
        except (URLError, TimeoutError, OSError) as exc:
            raise APIError(503, "The SCO upstream is unavailable.", "UPSTREAM_UNAVAILABLE") from exc


class ControlTowerServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, settings):
        super().__init__(address, ControlTowerHandler)
        self.settings = settings
        self.offline = None
        self.upstream = None
        if settings.mode == "offline":
            self.offline = OfflineSnapshot(settings.dataset_dir, settings.humidity_file)
        else:
            self.upstream = UpstreamClient(settings)


class ControlTowerHandler(BaseHTTPRequestHandler):
    server_version = "ControlTower/1.0"

    def log_message(self, fmt, *args):
        super().log_message(fmt, *args)

    def do_GET(self):
        try:
            parsed = urlsplit(self.path)
            if parsed.path.startswith("/api/"):
                self._get_api(parsed.path, parse_qs(parsed.query))
            else:
                self._serve_static(parsed.path)
        except Exception as exc:
            self._handle_exception(exc)

    def do_POST(self):
        try:
            path = urlsplit(self.path).path
            if not path.startswith("/api/"):
                raise APIError(404, "Endpoint not found.", "NOT_FOUND")
            payload = self._read_json()
            self._post_api(path, payload)
        except Exception as exc:
            self._handle_exception(exc)

    def _get_api(self, path, query):
        if path == "/api/health":
            self._health()
            return
        if path == "/api/overview":
            if self.server.offline:
                self._json(200, self.server.offline.overview())
            else:
                self._json(200, self.server.upstream.request("GET", "/overview"))
            return
        if path == "/api/next-lot":
            item = query.get("item", [""])[0].strip()
            location = query.get("location", ["LOC-WARE-001"])[0].strip()
            if not item or not location:
                raise APIError(400, "Both item and location are required.", "VALIDATION")
            if self.server.offline:
                result = self.server.offline.next_lot(item, location)
            else:
                result = self.server.upstream.request(
                    "GET", "/next-lot", {"item": item, "location": location}
                )
            self._json(200, result)
            return
        raise APIError(404, "Endpoint not found.", "NOT_FOUND")

    def _post_api(self, path, payload):
        if path == "/api/humidity/replay":
            if self.server.offline:
                result = self.server.offline.humidity.replay()
            else:
                result = self.server.upstream.request("POST", "/humidity/replay", payload=payload)
            self._json(200, result)
            return
        if path == "/api/humidity/live":
            if self.server.offline:
                raise APIError(
                    409,
                    "Live humidity ingestion requires live SCO mode; use offline replay instead.",
                    "OFFLINE_ONLY",
                )
            self._json(200, self.server.upstream.request("POST", "/humidity/live", payload=payload))
            return
        if path == "/api/issues/close":
            uid = str(payload.get("uid", "")).strip()
            comment = str(payload.get("comment", "")).strip()
            if not uid or not comment:
                raise APIError(400, "Both uid and a non-empty comment are required.", "VALIDATION")
            if self.server.offline:
                try:
                    result = self.server.offline.humidity.close(uid, comment)
                except KeyError as exc:
                    raise APIError(404, "Humidity issue not found.", "ISSUE_NOT_FOUND") from exc
            else:
                result = self.server.upstream.request(
                    "POST", "/issues/close", payload={"uid": uid, "comment": comment}
                )
            self._json(200, result)
            return
        raise APIError(404, "Endpoint not found.", "NOT_FOUND")

    def _health(self):
        if self.server.offline:
            self._json(
                200,
                {
                    "status": "ok",
                    "mode": "offline",
                    "service": {"status": "ok", "name": "control-tower"},
                    "upstream": {"status": "not-used", "detail": "Offline snapshot only"},
                    "snapshot": "2026-12-11T23:59:59",
                },
            )
            return
        try:
            overview = self.server.upstream.request("GET", "/overview")
            self._json(
                200,
                {
                    "status": "ok",
                    "mode": "live",
                    "service": {"status": "ok", "name": "control-tower"},
                    "upstream": {
                        "status": "connected",
                        "namespace": self.server.settings.namespace,
                    },
                    "snapshot": overview.get("snapshot") if isinstance(overview, dict) else None,
                },
            )
        except APIError as exc:
            self._json(
                503,
                {
                    "status": "degraded",
                    "mode": "live",
                    "service": {"status": "ok", "name": "control-tower"},
                    "upstream": {"status": "unavailable", "error": exc.message},
                },
            )

    def _read_json(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError as exc:
            raise APIError(400, "Invalid Content-Length header.", "VALIDATION") from exc
        if length < 0 or length > MAX_BODY_BYTES:
            raise APIError(413, "JSON request body is too large.", "BODY_TOO_LARGE")
        if length == 0:
            return {}
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise APIError(400, "Request body must be valid JSON.", "INVALID_JSON") from exc
        if not isinstance(payload, dict):
            raise APIError(400, "JSON request body must be an object.", "VALIDATION")
        return payload

    def _serve_static(self, path):
        relative = "index.html" if path in {"", "/"} else path.lstrip("/")
        candidate = (STATIC_DIR / relative).resolve()
        if not candidate.is_relative_to(STATIC_DIR.resolve()) or not candidate.is_file():
            raise APIError(404, "Static resource not found.", "NOT_FOUND")
        content = candidate.read_bytes()
        content_type = mimetypes.guess_type(candidate.name)[0] or "application/octet-stream"
        if content_type.startswith("text/") or content_type in {"application/javascript", "application/json"}:
            content_type += "; charset=utf-8"
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-cache")
        self._security_headers()
        self.end_headers()
        self.wfile.write(content)

    def _security_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self'; style-src 'self'; "
            "img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'",
        )

    def _json(self, status, payload):
        content = json.dumps(payload, ensure_ascii=True, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self._security_headers()
        self.end_headers()
        self.wfile.write(content)

    def _handle_exception(self, exc):
        if isinstance(exc, APIError):
            self._json(exc.status, {"error": {"code": exc.code, "message": exc.message}})
            return
        if isinstance(exc, ValueError):
            self._json(400, {"error": {"code": "VALIDATION", "message": str(exc)}})
            return
        traceback.print_exc()
        self._json(
            500,
            {"error": {"code": "INTERNAL_ERROR", "message": "The service could not complete the request."}},
        )


def make_server(settings, host="0.0.0.0"):
    return ControlTowerServer((host, settings.port), settings)


def main():
    parser = argparse.ArgumentParser(description="CrunchCo Monday Control Tower")
    parser.add_argument("--mode", choices=("live", "offline"), default=None)
    parser.add_argument("--port", type=int, default=None)
    args = parser.parse_args()
    settings = load_settings(args)
    server = make_server(settings)
    host, port = server.server_address[:2]
    print(f"Control Tower listening on http://{host}:{port} in {settings.mode} mode", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
