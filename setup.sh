#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
ROOT=$(pwd)
CE_REPO=https://github.com/intersystems-community/sco-community-setup-example.git
WORKBENCH_REPO=https://github.com/intersystems-community/sco-workbench.git

command -v docker >/dev/null 2>&1 || { echo "Docker is required." >&2; exit 1; }

if [ "${1:-}" = "--offline" ]; then
  docker compose --profile offline up -d --build control-tower-offline
  echo "Offline Control Tower: http://localhost:${CONTROL_TOWER_HOST_PORT:-8080}"
  exit 0
fi

ensure_repo() {
  if [ ! -d "$2/.git" ]; then
    command -v git >/dev/null 2>&1 || { echo "git is required to fetch $2." >&2; exit 1; }
    git clone --depth 1 "$1" "$2"
  fi
}

set_superuser_password() {
  # The community image ships SuperUser/SYS with ChangePassword set.
  # Writing the same password leaves that flag set, so Atelier returns 401.
  local deadline=$((SECONDS + 300))
  local output=""
  while [ "$SECONDS" -lt "$deadline" ]; do
    output=$(
      printf 'set p("Password")="%s"\nset p("ChangePassword")=0\nset p("PasswordNeverExpires")=1\nset sc=##class(Security.Users).Modify("SuperUser",.p)\nif '\''sc { write "PASSWORD_SETUP_FAILED ",$system.Status.GetErrorText(sc),! do $system.Process.Terminate($job,1) }\nwrite "PASSWORD_SETUP_OK",!\nhalt\n' \
        "$SCO_PASSWORD" \
        | docker compose exec -T sco iris session iris -U %SYS 2>&1
    ) || true
    if printf '%s\n' "$output" | grep -q 'PASSWORD_SETUP_OK'; then
      return 0
    fi
    sleep 3
  done
  printf '%s\n' "$output" >&2
  echo "SuperUser password setup failed" >&2
  exit 1
}

ensure_repo "$CE_REPO" "$ROOT/sco-ce-setup"
ensure_repo "$WORKBENCH_REPO" "$ROOT/sco-workbench"

NAMESPACE="${SCO_NAMESPACE:-SC}"
SCO_PASSWORD="${SCO_PASSWORD:-SYS}"
SCO_VOLUME="monday-control-tower_sco-data"
ZPM_URL="https://github.com/intersystems/ipm/releases/download/v0.10.11/zpm.xml"

echo "[0/4] Preparing SCO data volume"
docker volume create "$SCO_VOLUME" >/dev/null
docker run --rm -v "$SCO_VOLUME:/external/dur" python:3.11-alpine chown -R 51773:51773 /external/dur

echo "[1/4] Starting SCO, WebGateway, and Workbench"
docker compose up -d --build --wait sco webgateway workbench

echo "[2/4] Waiting for SCO services"
set_superuser_password
docker compose run --rm installer python /workspace/install.py --wait

echo "[3/4] Preparing IPM and Control Tower module"

ZPM_FILE="$ROOT/zpm.xml"
if [ ! -f "$ZPM_FILE" ]; then
  curl -fsSL -o "$ZPM_FILE" "$ZPM_URL"
fi
SCO_CONTAINER=$(docker compose ps -q sco)
docker cp "$ZPM_FILE" "$SCO_CONTAINER:/tmp/zpm.xml"
for ns in %SYS "$NAMESPACE"; do
  printf 'd $system.OBJ.Load("/tmp/zpm.xml","ck")\nhalt\n' | docker compose exec -T sco iris session iris -U "$ns"
done
printf 'd $system.OBJ.Load("/external/controltower-src/install/ControlTower.Installer.cls","ck")\nhalt\n' | docker compose exec -T sco iris session iris -U "$NAMESPACE"
printf 'zpm "load /external/controltower -verbose"\nhalt\n' | docker compose exec -T sco iris session iris -U "$NAMESPACE"

echo "[4/4] Loading data and building native analytics"
docker compose run --rm installer
docker compose up -d --build control-tower

echo
echo "Control Tower:       http://localhost:${CONTROL_TOWER_HOST_PORT:-8080}"
echo "SCO Workbench:       http://localhost:${WORKBENCH_HOST_PORT:-3000}"
echo "Management Portal:   http://localhost:${SCO_HOST_WEB_PORT:-52773}/csp/sys/%25CSP.Portal.Home.zen"
