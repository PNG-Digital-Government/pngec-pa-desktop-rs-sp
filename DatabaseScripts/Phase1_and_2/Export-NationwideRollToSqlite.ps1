<#
.SYNOPSIS
    PNGEC Phase 1 & 2 Section 7: Nationwide Offline Voter Roll SQLite Builder
    Exports the complete national voter roll from SQL Server into an optimized SQLite database file,
    matching the Android Room schema, generates a SHA-256 checksum and ZIP archive, and publishes to the API uploads directory.

.PARAMETER ServerInstance
    SQL Server hostname or instance (defaults to 'localhost')
.PARAMETER DatabaseName
    SQL Server source database (defaults to 'pngec-staging')
.PARAMETER SqlUser
    SQL Server username (leave empty for Windows Authentication)
.PARAMETER SqlPassword
    SQL Server password (leave empty for Windows Authentication)
.PARAMETER OutputDir
    Target output directory for the generated .db, .zip, and .sha256 files
.PARAMETER ApiUploadsDir
    API uploads directory for offline rolls
#>
param(
    [string]$ServerInstance = "localhost",
    [string]$DatabaseName = "pngec-staging",
    [string]$SqlUser = "",
    [string]$SqlPassword = "",
    [string]$OutputDir = "$PSScriptRoot\OfflineRolls",
    [string]$ApiUploadsDir = "$PSScriptRoot\..\..\PNGEC.API\uploads\offline_roll"
)

Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  PNGEC NATIONWIDE OFFLINE VOTER ROLL BUILDER (SECTION 7)       " -ForegroundColor Yellow
Write-Host "=================================================================" -ForegroundColor Cyan

if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$canonicalDbName = "pngec_nationwide_roll.db"
$canonicalDbPath = Join-Path $OutputDir $canonicalDbName
$timestampDbName = "pngec_nationwide_roll_$timestamp.db"
$timestampDbPath = Join-Path $OutputDir $timestampDbName
$canonicalZipPath = Join-Path $OutputDir "pngec_nationwide_roll.zip"
$checksumFilePath = "$canonicalDbPath.sha256"
$csvTempPath = Join-Path $OutputDir "temp_roll_$timestamp.csv"

Write-Host "[1/5] Extracting voter records from SQL Server [$ServerInstance \ $DatabaseName]..." -ForegroundColor Green

$sqlQuery = @"
SET NOCOUNT ON;
SELECT 
    ISNULL(ElectorId, 0) AS electorId,
    ISNULL(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(FName,'') + ' ' + ISNULL(LName,''))), char(10), ''), char(13), ''), '') AS voterName,
    ISNULL(REPLACE(REPLACE(LName, char(10), ''), char(13), ''), '') AS lName,
    ISNULL(REPLACE(REPLACE(FName, char(10), ''), char(13), ''), '') AS fName,
    ISNULL(Gender, '') AS gender,
    ISNULL(CONVERT(VARCHAR(20), DOB, 120), '') AS dob,
    ISNULL(ProvinceId, 0) AS provinceId,
    ISNULL(DistrictId, 0) AS districtId,
    ISNULL(LLGId, 0) AS llgId,
    ISNULL(WardId, 0) AS wardId,
    ISNULL(LocationId, 0) AS locationId,
    ISNULL(Status, 'OLD') AS status,
    ISNULL(SevisPassId, '') AS sevisPassId,
    ISNULL(SevisPassStatus, '') AS sevisPassStatus
FROM dbo.tblroll WITH (NOLOCK)
"@

if ($SqlUser -ne "" -and $SqlPassword -ne "") {
    sqlcmd -S $ServerInstance -U $SqlUser -P $SqlPassword -d $DatabaseName -Q $sqlQuery -s "|" -W -h -1 -o $csvTempPath
} else {
    sqlcmd -S $ServerInstance -E -d $DatabaseName -Q $sqlQuery -s "|" -W -h -1 -o $csvTempPath
}

if (-not (Test-Path $csvTempPath) -or (Get-Item $csvTempPath).Length -eq 0) {
    Write-Host "[!] Warning: No records found or extraction empty." -ForegroundColor Yellow
}

Write-Host "[2/5] Initializing optimized SQLite schema matching Android Room..." -ForegroundColor Green

$schemaSql = @"
CREATE TABLE IF NOT EXISTS voterslist (
    electorId INTEGER PRIMARY KEY,
    tempElectorId INTEGER DEFAULT 0,
    oldElectorID INTEGER DEFAULT 0,
    voterName TEXT,
    lName TEXT,
    fName TEXT,
    gender TEXT,
    dob TEXT,
    provinceId INTEGER DEFAULT 0,
    districtId INTEGER DEFAULT 0,
    llgId INTEGER DEFAULT 0,
    wardId INTEGER DEFAULT 0,
    locationId INTEGER DEFAULT 0,
    status TEXT DEFAULT 'OLD',
    sevisPassId TEXT,
    sevisPassStatus TEXT,
    uploadId TEXT,
    isSyncToServer INTEGER DEFAULT 1,
    isDataUploaded INTEGER DEFAULT 1,
    isImageUploaded INTEGER DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_voters_ward ON voterslist(wardId);
CREATE INDEX IF NOT EXISTS idx_voters_name ON voterslist(voterName);
CREATE INDEX IF NOT EXISTS idx_voters_sevispass ON voterslist(sevisPassId);
CREATE INDEX IF NOT EXISTS idx_voters_uploadid ON voterslist(uploadId);
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
"@

# Clean up canonical file before rebuild
if (Test-Path $canonicalDbPath) {
    Remove-Item $canonicalDbPath -Force
}

$schemaTempPath = Join-Path $OutputDir "temp_schema_$timestamp.sql"
Set-Content -Path $schemaTempPath -Value $schemaSql -Encoding UTF8
Get-Content $schemaTempPath | sqlite3 $canonicalDbPath
Remove-Item $schemaTempPath -Force

Write-Host "[3/5] Importing records into SQLite database..." -ForegroundColor Green

if (Test-Path $csvTempPath) {
    $records = Get-Content $csvTempPath
    $insertStatements = New-Object System.Text.StringBuilder
    [void]$insertStatements.AppendLine("BEGIN TRANSACTION;")

    $imported = 0
    foreach ($line in $records) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line.Split("|")
        if ($parts.Count -ge 12) {
            $electorId = $parts[0].Trim()
            if ($electorId -notmatch '^\d+$') { continue }
            $voterName = $parts[1].Replace("'", "''").Trim()
            $lName = $parts[2].Replace("'", "''").Trim()
            $fName = $parts[3].Replace("'", "''").Trim()
            $gender = $parts[4].Trim()
            $dob = $parts[5].Trim()
            $provinceId = [int]($parts[6].Trim())
            $districtId = [int]($parts[7].Trim())
            $llgId = [int]($parts[8].Trim())
            $wardId = [int]($parts[9].Trim())
            $locationId = [int]($parts[10].Trim())
            $status = $parts[11].Trim()
            $sevisPassId = if ($parts.Count -gt 12) { $parts[12].Trim() } else { "" }
            $sevisPassStatus = if ($parts.Count -gt 13) { $parts[13].Trim() } else { "" }
            $uploadId = if ($parts.Count -gt 14) { $parts[14].Trim() } else { "" }

            [void]$insertStatements.AppendLine("INSERT OR IGNORE INTO voterslist (electorId, voterName, lName, fName, gender, dob, provinceId, districtId, llgId, wardId, locationId, status, sevisPassId, sevisPassStatus, uploadId) VALUES ($electorId, '$voterName', '$lName', '$fName', '$gender', '$dob', $provinceId, $districtId, $llgId, $wardId, $locationId, '$status', '$sevisPassId', '$sevisPassStatus', '$uploadId');")
            $imported++
        }
    }
    [void]$insertStatements.AppendLine("COMMIT;")
    [void]$insertStatements.AppendLine("VACUUM;")

    $importTempPath = Join-Path $OutputDir "temp_import_$timestamp.sql"
    Set-Content -Path $importTempPath -Value $insertStatements.ToString() -Encoding UTF8
    Get-Content $importTempPath | sqlite3 $canonicalDbPath
    Remove-Item $importTempPath -Force
    Remove-Item $csvTempPath -Force
}

$countQuery = "SELECT COUNT(*) FROM voterslist;"
$recordCount = (sqlite3 $canonicalDbPath $countQuery)
if ($null -eq $recordCount) { $recordCount = "0" } else { $recordCount = $recordCount.ToString().Trim() }
$dbSizeMb = [math]::Round(((Get-Item $canonicalDbPath).Length / 1MB), 2)
Write-Host "      SQLite DB created successfully: $canonicalDbName ($dbSizeMb MB, $recordCount voters)" -ForegroundColor Cyan

# Keep timestamped copy for versioning
Copy-Item -Path $canonicalDbPath -Destination $timestampDbPath -Force

Write-Host "[4/5] Generating cryptographic SHA-256 checksum and ZIP archive..." -ForegroundColor Green
$sha256 = (Get-FileHash -Path $canonicalDbPath -Algorithm SHA256).Hash
Set-Content -Path $checksumFilePath -Value "$sha256 *$canonicalDbName"
Set-Content -Path "$timestampDbPath.sha256" -Value "$sha256 *$timestampDbName"

if (Test-Path $canonicalZipPath) {
    Remove-Item $canonicalZipPath -Force
}
Compress-Archive -Path $canonicalDbPath -DestinationPath $canonicalZipPath -Force
$zipSizeMb = [math]::Round(((Get-Item $canonicalZipPath).Length / 1MB), 2)
Write-Host "      ZIP archive created: $canonicalZipPath ($zipSizeMb MB)" -ForegroundColor Cyan

Write-Host "[5/5] Publishing files to API uploads directory..." -ForegroundColor Green
$targetDirs = @(
    $ApiUploadsDir,
    (Join-Path $PSScriptRoot "..\..\publish\api\uploads\offline_roll")
)

foreach ($targetDir in $targetDirs) {
    try {
        if (-not (Test-Path $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        }
        Copy-Item -Path $canonicalDbPath -Destination $targetDir -Force
        Copy-Item -Path $canonicalZipPath -Destination $targetDir -Force
        Copy-Item -Path $checksumFilePath -Destination $targetDir -Force
        Write-Host "      Copied to: $targetDir" -ForegroundColor Gray
    } catch {
        Write-Host "      Notice: Could not copy to $targetDir ($($_.Exception.Message))" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  NATIONWIDE OFFLINE ROLL GENERATION COMPLETE!                  " -ForegroundColor Green
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  Database File: $canonicalDbPath" -ForegroundColor White
Write-Host "  ZIP Package:   $canonicalZipPath" -ForegroundColor White
Write-Host "  SHA256 File:   $checksumFilePath" -ForegroundColor White
Write-Host "  SHA-256 Hash:  $sha256" -ForegroundColor Yellow
Write-Host "  Total Records: $recordCount" -ForegroundColor Green
Write-Host "  Download URLs for Mobile Client:" -ForegroundColor Cyan
Write-Host "    - http://<ServerIP>:57712/uploads/offline_roll/pngec_nationwide_roll.zip" -ForegroundColor White
Write-Host "    - http://<ServerIP>:57712/uploads/offline_roll/pngec_nationwide_roll.db" -ForegroundColor White
Write-Host "    - http://<ServerIP>:57712/api/mobile/Voter/DownloadNationwideRoll" -ForegroundColor White
Write-Host "=================================================================" -ForegroundColor Cyan
