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

function Invoke-IrisSession {
    param(
        [Parameter(Mandatory)][string[]]$Lines,
        [string]$Namespace = "%SYS",
        [string]$Step = "IRIS session"
    )
    # powershell -File injects a UTF-8 BOM into a child process stdin stream.
    # IRIS treats that byte as <SYNTAX>, so feed the session from a file instead.
    $inputFile = New-TemporaryFile
    $outputFile = New-TemporaryFile
    try {
        $payload = ((@($Lines) + "halt") -join "`n") + "`n"
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($inputFile.FullName, $payload, $encoding)
        $command = "docker compose exec -T sco iris session iris -U $Namespace < `"$($inputFile.FullName)`" > `"$($outputFile.FullName)`" 2>&1"
        cmd /c $command | Out-Null
        $exitCode = $LASTEXITCODE
        if (Test-Path $outputFile.FullName) {
            $combined = [System.IO.File]::ReadAllText($outputFile.FullName)
        } else {
            $combined = ""
        }
    } finally {
        Remove-Item $inputFile.FullName, $outputFile.FullName -Force -ErrorAction SilentlyContinue
    }
    $global:LASTEXITCODE = $exitCode
    if ($exitCode -ne 0 -or $combined -match '<SYNTAX>') {
        throw "$Step failed.`n$combined"
    }
    $combined
}

function Set-SuperUserPassword {
    param([string]$Password)
    # The community image ships SuperUser/SYS with ChangePassword set.
    # Writing the same password leaves that flag set, so Atelier returns 401.
    $deadline = (Get-Date).AddSeconds(300)
    $lastOutput = ""
    $lines = @(
        ('set p("Password")="{0}"' -f $Password),
        'set p("ChangePassword")=0',
        'set p("PasswordNeverExpires")=1',
        'set sc=##class(Security.Users).Modify("SuperUser",.p)',
        'if ''sc { write "PASSWORD_SETUP_FAILED ",$system.Status.GetErrorText(sc),! do $system.Process.Terminate($job,1) }',
        'write "PASSWORD_SETUP_OK",!'
    )
    while ((Get-Date) -lt $deadline) {
        try {
            $lastOutput = Invoke-IrisSession -Lines $lines -Namespace "%SYS" -Step "SuperUser password setup"
        } catch {
            $lastOutput = $_.Exception.Message
            Start-Sleep -Seconds 3
            continue
        }
        if ($lastOutput -match 'PASSWORD_SETUP_OK') {
            return
        }
        Start-Sleep -Seconds 3
    }
    throw "SuperUser password setup failed.`n$lastOutput"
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

$Namespace = if ($env:SCO_NAMESPACE) { $env:SCO_NAMESPACE } else { "SC" }
$ScoPassword = if ($env:SCO_PASSWORD) { $env:SCO_PASSWORD } else { "SYS" }
$ScoVolume = "monday-control-tower_sco-data"
$ZpmUrl = "https://github.com/intersystems/ipm/releases/download/v0.10.11/zpm.xml"

Write-Output "[0/4] Preparing SCO data volume"
docker volume create $ScoVolume | Out-Null
Assert-NativeSuccess "SCO volume creation"
docker run --rm -v "${ScoVolume}:/external/dur" python:3.11-alpine chown -R 51773:51773 /external/dur
Assert-NativeSuccess "SCO volume ownership"

Write-Output "[1/4] Starting SCO, WebGateway, and Workbench"
docker compose up -d --build --wait sco webgateway workbench
Assert-NativeSuccess "Core container startup"

Write-Output "[2/4] Waiting for SCO services"
Set-SuperUserPassword $ScoPassword
docker compose run --rm installer python /workspace/install.py --wait
Assert-NativeSuccess "Service readiness"

Write-Output "[3/4] Preparing IPM and Control Tower module"

$ZpmPath = Join-Path $Root "zpm.xml"
if (-not (Test-Path $ZpmPath)) {
    curl.exe -fsSL -o $ZpmPath $ZpmUrl
    Assert-NativeSuccess "Downloading zpm.xml"
}
$ScoContainer = docker compose ps -q sco
docker cp $ZpmPath "${ScoContainer}:/tmp/zpm.xml"
Assert-NativeSuccess "Copying zpm.xml"
foreach ($ns in @("%SYS", $Namespace)) {
    Invoke-IrisSession -Lines @('d $system.OBJ.Load("/tmp/zpm.xml","ck")') -Namespace $ns -Step "IPM installation in $ns" | Write-Output
}
Invoke-IrisSession -Lines @('d $system.OBJ.Load("/external/controltower-src/install/ControlTower.Installer.cls","ck")') -Namespace $Namespace -Step "ControlTower.Installer class load" | Write-Output
Invoke-IrisSession -Lines @('zpm "load /external/controltower -verbose"') -Namespace $Namespace -Step "IPM module load" | Write-Output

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
