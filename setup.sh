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

ensure_repo "$CE_REPO" "$ROOT/sco-ce-setup"
ensure_repo "$WORKBENCH_REPO" "$ROOT/sco-workbench"

echo "[1/4] Starting SCO, WebGateway, and Workbench"
docker compose up -d --build sco webgateway workbench

echo "[2/4] Waiting for SCO services"
docker compose run --rm installer python /workspace/install.py --wait

echo "[3/4] Loading the Control Tower IPM module"
printf 'zpm "load /external/controltower -verbose"\nhalt\n' | docker compose exec -T sco iris session iris -U "${SCO_NAMESPACE:-SC}"

echo "[4/4] Loading data and building native analytics"
docker compose run --rm installer
docker compose up -d --build control-tower

echo
echo "Control Tower:       http://localhost:${CONTROL_TOWER_HOST_PORT:-8080}"
echo "SCO Workbench:       http://localhost:${WORKBENCH_HOST_PORT:-3000}"
echo "Management Portal:   http://localhost:${SCO_HOST_WEB_PORT:-52773}/csp/sys/%25CSP.Portal.Home.zen"
