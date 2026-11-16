<#
.SYNOPSIS
    PNGEC Phase 1: Automated Training Deployment with Health Check and Automatic Rollback
.DESCRIPTION
    Stops the IIS AppPool, backs up current files, deploys the new API release,
    starts the AppPool, and executes automated health probes. Automatically rolls back on failure.
#>

param(
    [string]$SourcePath = "PNGEC.API\bin\Release\netcoreapp2.2\publish",
    [string]$DeployPath = "C:\inetpub\wwwroot\PNGEC_API",
    [string]$AppPoolName = "PNGEC_API_Pool",
    [string]$HealthCheckUrl = "http://localhost:57712/api/User/UserLogin",
    [switch]$WhatIf
)

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " PNGEC Phase 1: Automated Training Environment Deployment" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

$BackupRoot = "C:\PNGEC_Backups"
$Timestamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$BackupFolder = Join-Path $BackupRoot "Backup_$Timestamp"

if ($WhatIf) {
    Write-Host "[WHATIF] Would deploy from '$SourcePath' to '$DeployPath' with rollback protection." -ForegroundColor Yellow
    exit 0
}

# 1. Create Backup of existing deployment
if (Test-Path $DeployPath) {
    Write-Host "[+] Creating backup at '$BackupFolder'..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $BackupFolder -Force | Out-Null
    Copy-Item -Path "$DeployPath\*" -Destination $BackupFolder -Recurse -Force
    Write-Host "[OK] Current release backed up." -ForegroundColor Green
}

# 2. Stop IIS App Pool if IIS is present
$hasIIS = Get-Module -ListAvailable -Name WebAdministration
if ($hasIIS) {
    Import-Module WebAdministration
    if (Test-Path "IIS:\AppPools\$AppPoolName") {
        Write-Host "[+] Stopping App Pool '$AppPoolName'..." -ForegroundColor Yellow
        Stop-WebAppPool -Name $AppPoolName
        Start-Sleep -Seconds 3
    }
}

# 3. Deploy New Files
try {
    Write-Host "[+] Deploying new binaries to '$DeployPath'..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $DeployPath -Force | Out-Null
    Copy-Item -Path "$SourcePath\*" -Destination $DeployPath -Recurse -Force
    Write-Host "[OK] Files copied successfully." -ForegroundColor Green
} catch {
    Write-Error "Deployment failed during file copy: $_"
    exit 1
}

# 4. Start IIS App Pool
if ($hasIIS -and (Test-Path "IIS:\AppPools\$AppPoolName")) {
    Write-Host "[+] Starting App Pool '$AppPoolName'..." -ForegroundColor Yellow
    Start-WebAppPool -Name $AppPoolName
    Start-Sleep -Seconds 5
}

# 5. Automated Health Probe with Automatic Rollback
Write-Host "[+] Performing Health Probe against '$HealthCheckUrl'..." -ForegroundColor Yellow
$healthy = $false
$retries = 5

for ($i = 1; $i -le $retries; $i++) {
    try {
        $res = Invoke-WebRequest -Uri $HealthCheckUrl -Method Options -UseBasicParsing -TimeoutSec 5 -ErrorAction SilentlyContinue
        if ($res.StatusCode -in 200, 204, 405) {
            $healthy = $true
            break
        }
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -in 200, 204, 405) {
            $healthy = $true
            break
        }
    }
    Write-Host "   Attempt $i/$retries waiting for endpoint to respond..." -ForegroundColor DarkGray
    Start-Sleep -Seconds 3
}

if ($healthy) {
    Write-Host "[SUCCESS] Health Check passed! Deployment successfully verified." -ForegroundColor Green
} else {
    Write-Warning "[FAIL] Health Check failed! Initiating automatic rollback to '$BackupFolder'..."
    if (Test-Path $BackupFolder) {
        Copy-Item -Path "$BackupFolder\*" -Destination $DeployPath -Recurse -Force
        if ($hasIIS -and (Test-Path "IIS:\AppPools\$AppPoolName")) {
            Restart-WebAppPool -Name $AppPoolName
        }
        Write-Host "[OK] Rollback completed. Previous stable version restored." -ForegroundColor Yellow
    }
    exit 1
}
