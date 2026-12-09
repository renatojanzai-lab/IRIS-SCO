[CmdletBinding()]
param(
    [switch]$Offline
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root
$CeRepo = "https://github.com/intersystems-community/sco-community-setup-example.git"
$WorkbenchRepo = "https://github.com/intersystems-community/sco-workbench.git"

function Assert-NativeSuccess {
    param([string]$Step)
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed with exit code $LASTEXITCODE"
    }
}

function Ensure-Repo {
    param([string]$Url, [string]$Path)
    if (-not (Test-Path (Join-Path $Path ".git"))) {
        git clone --depth 1 $Url $Path
        Assert-NativeSuccess "Cloning $Path"
    }
}

docker version --format '{{.Server.Version}}' | Out-Null
Assert-NativeSuccess "Docker connection"

if ($Offline) {
    docker compose --profile offline up -d --build control-tower-offline
    Assert-NativeSuccess "Offline startup"
    $Port = if ($env:CONTROL_TOWER_HOST_PORT) { $env:CONTROL_TOWER_HOST_PORT } else { "8080" }
    Write-Output "Offline Control Tower: http://localhost:$Port"
    exit 0
}

Ensure-Repo $CeRepo (Join-Path $Root "sco-ce-setup")
Ensure-Repo $WorkbenchRepo (Join-Path $Root "sco-workbench")

Write-Output "[1/4] Starting SCO, WebGateway, and Workbench"
docker compose up -d --build sco webgateway workbench
Assert-NativeSuccess "Core container startup"

Write-Output "[2/4] Waiting for SCO services"
docker compose run --rm installer python /workspace/install.py --wait
Assert-NativeSuccess "Service readiness"

Write-Output "[3/4] Loading the Control Tower IPM module"
$Namespace = if ($env:SCO_NAMESPACE) { $env:SCO_NAMESPACE } else { "SC" }
@('zpm "load /external/controltower -verbose"', "halt") | docker compose exec -T sco iris session iris -U $Namespace
Assert-NativeSuccess "IPM module load"

Write-Output "[4/4] Loading data and building native analytics"
docker compose run --rm installer
Assert-NativeSuccess "Application installation"
docker compose up -d --build control-tower
Assert-NativeSuccess "Control Tower startup"

$ControlPort = if ($env:CONTROL_TOWER_HOST_PORT) { $env:CONTROL_TOWER_HOST_PORT } else { "8080" }
$WorkbenchPort = if ($env:WORKBENCH_HOST_PORT) { $env:WORKBENCH_HOST_PORT } else { "3000" }
$PortalPort = if ($env:SCO_HOST_WEB_PORT) { $env:SCO_HOST_WEB_PORT } else { "52773" }
Write-Output ""
Write-Output "Control Tower:       http://localhost:$ControlPort"
Write-Output "SCO Workbench:       http://localhost:$WorkbenchPort"
Write-Output "Management Portal:   http://localhost:$PortalPort/csp/sys/%25CSP.Portal.Home.zen"
