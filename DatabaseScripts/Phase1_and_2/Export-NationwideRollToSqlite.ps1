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

# Locate sqlite3.exe in script folder, C:\PNGEC, or PATH (avoids needing System32 permissions)
$sqliteCandidates = @(
    (Join-Path $PSScriptRoot "sqlite3.exe"),
    "C:\PNGEC\sqlite3.exe"
)
$sqliteExe = $sqliteCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $sqliteExe) {
    $cmdSqlite = Get-Command sqlite3 -ErrorAction SilentlyContinue
    if ($cmdSqlite) { $sqliteExe = $cmdSqlite.Source }
}
if (-not $sqliteExe) {
    Write-Host "[ERROR] sqlite3.exe not found! Copy sqlite3.exe into '$PSScriptRoot' or 'C:\PNGEC\' and re-run." -ForegroundColor Red
    exit 1
}
$sqliteDir = Split-Path $sqliteExe -Parent
if ($env:PATH -notlike "*$sqliteDir*") {
    $env:PATH = "$sqliteDir;$env:PATH"
}
Write-Host "Using sqlite3: $sqliteExe" -ForegroundColor Gray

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

# Auto-read SQL Server connection settings from C:\PNGEC\API\appsettings.json if available
$appSettingsCandidates = @(
    "C:\PNGEC\API\appsettings.json",
    (Join-Path $PSScriptRoot "..\..\PNGEC.API\appsettings.json")
)
foreach ($appSettingsPath in $appSettingsCandidates) {
    if (Test-Path $appSettingsPath) {
        try {
            $appCfg = Get-Content $appSettingsPath -Raw | ConvertFrom-Json
            $connStr = $appCfg.ConnectionStrings.DefaultConnection
            if ($connStr) {
                $kv = @{}
                foreach ($seg in $connStr.Split(";")) {
                    $idx = $seg.IndexOf("=")
                    if ($idx -gt 0) {
                        $k = $seg.Substring(0, $idx).Trim().ToLower()
                        $v = $seg.Substring($idx + 1).Trim()
                        $kv[$k] = $v
                    }
                }
                if ($ServerInstance -eq "localhost") {
                    if ($kv.ContainsKey("data source")) { $ServerInstance = $kv["data source"] }
                    elseif ($kv.ContainsKey("server")) { $ServerInstance = $kv["server"] }
                }
                if ($SqlUser -eq "") {
                    if ($kv.ContainsKey("user id")) { $SqlUser = $kv["user id"] }
                    elseif ($kv.ContainsKey("uid")) { $SqlUser = $kv["uid"] }
                }
                if ($SqlPassword -eq "") {
                    if ($kv.ContainsKey("password")) { $SqlPassword = $kv["password"] }
                    elseif ($kv.ContainsKey("pwd")) { $SqlPassword = $kv["pwd"] }
                }
                Write-Host "      Loaded SQL connection target from $appSettingsPath -> [$ServerInstance]" -ForegroundColor Gray
                break
            }
        } catch {}
    }
}

# Build candidate SQL Server targets (handles named instances like .\SQLEXPRESS or TCP when Named Pipes is disabled)
$candidateServers = New-Object System.Collections.Generic.List[string]
$candidateServers.Add($ServerInstance)
if ($ServerInstance -eq "localhost" -or $ServerInstance -eq ".") {
    $candidateServers.Add("tcp:127.0.0.1")
    $candidateServers.Add("tcp:localhost")
}
Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "MSSQL$*" -and $_.Status -eq "Running" } | ForEach-Object {
    $instName = $_.Name.Substring(6)
    $candidateServers.Add(".\$instName")
    $candidateServers.Add("localhost\$instName")
}

$workingServer = $null
foreach ($cand in ($candidateServers | Select-Object -Unique)) {
    if ($SqlUser -ne "" -and $SqlPassword -ne "") {
        $null = sqlcmd -S $cand -U $SqlUser -P $SqlPassword -d $DatabaseName -Q "SELECT 1" -l 5 2>$null
    } else {
        $null = sqlcmd -S $cand -E -d $DatabaseName -Q "SELECT 1" -l 5 2>$null
    }
    if ($LASTEXITCODE -eq 0) {
        $workingServer = $cand
        break
    }
}
if (-not $workingServer) {
    Write-Host "[ERROR] Could not connect to SQL Server database [$DatabaseName] using any candidate: $($candidateServers -join ', ')." -ForegroundColor Red
    Write-Host "        Tip: Check SSMS server name (e.g. .\SQLEXPRESS) and pass -ServerInstance '...' (and -SqlUser / -SqlPassword if using SQL login)." -ForegroundColor Yellow
    exit 1
}
$ServerInstance = $workingServer
Write-Host "      Connected to SQL Server [$ServerInstance \ $DatabaseName]" -ForegroundColor Cyan

$sqlQuery = @"
SET NOCOUNT ON;
DECLARE @HasSevis BIT = CASE WHEN COL_LENGTH('dbo.tblroll', 'SevisPassId') IS NOT NULL AND COL_LENGTH('dbo.tblroll', 'SevisPassStatus') IS NOT NULL THEN 1 ELSE 0 END;
DECLARE @DynSql NVARCHAR(MAX) = N'
SELECT 
    ISNULL(ElectorId, 0) AS electorId,
    ISNULL(REPLACE(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(FName,'''') + '' '' + ISNULL(LName,''''))), char(10), ''''), char(13), ''''), ''|'', '' ''), '''') AS voterName,
    ISNULL(REPLACE(REPLACE(REPLACE(LName, char(10), ''''), char(13), ''''), ''|'', '' ''), '''') AS lName,
    ISNULL(REPLACE(REPLACE(REPLACE(FName, char(10), ''''), char(13), ''''), ''|'', '' ''), '''') AS fName,
    ISNULL(REPLACE(Gender, ''|'', ''''), '''') AS gender,
    ISNULL(CONVERT(VARCHAR(20), DOB, 120), '''') AS dob,
    ISNULL(ProvinceId, 0) AS provinceId,
    ISNULL(DistrictId, 0) AS districtId,
    ISNULL(LLGId, 0) AS llgId,
    ISNULL(WardId, 0) AS wardId,
    ISNULL(LocationId, 0) AS locationId,
    ISNULL(REPLACE(Status, ''|'', ''''), ''OLD'') AS status, ' +
    CASE WHEN @HasSevis = 1
        THEN N'ISNULL(REPLACE(SevisPassId, ''|'', ''''), '''') AS sevisPassId, ISNULL(REPLACE(SevisPassStatus, ''|'', ''''), '''') AS sevisPassStatus '
        ELSE N''''' AS sevisPassId, '''' AS sevisPassStatus '
    END +
N'FROM dbo.tblroll WITH (NOLOCK)';
EXEC sp_executesql @DynSql;
"@

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$queryTempPath = Join-Path $OutputDir "temp_query_$timestamp.sql"
[System.IO.File]::WriteAllText($queryTempPath, $sqlQuery, $utf8NoBom)

if ($SqlUser -ne "" -and $SqlPassword -ne "") {
    $sqlOut = sqlcmd -S $ServerInstance -U $SqlUser -P $SqlPassword -d $DatabaseName -i $queryTempPath -s "|" -W -h -1 -o $csvTempPath 2>&1
} else {
    $sqlOut = sqlcmd -S $ServerInstance -E -d $DatabaseName -i $queryTempPath -s "|" -W -h -1 -o $csvTempPath 2>&1
}
Remove-Item $queryTempPath -Force -ErrorAction SilentlyContinue

if ($LASTEXITCODE -ne 0 -or -not (Test-Path $csvTempPath) -or (Get-Item $csvTempPath).Length -eq 0) {
    Write-Host "[ERROR] sqlcmd extraction failed or empty (ExitCode: $LASTEXITCODE)." -ForegroundColor Red
    if ($sqlOut) { $sqlOut | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow } }
    if (Test-Path $csvTempPath) {
        Get-Content $csvTempPath -TotalCount 10 | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    }
    exit 1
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
"@

# Clean up canonical file before rebuild
if (Test-Path $canonicalDbPath) {
    Remove-Item $canonicalDbPath -Force
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$schemaTempPath = Join-Path $OutputDir "temp_schema_$timestamp.sql"
[System.IO.File]::WriteAllText($schemaTempPath, $schemaSql, $utf8NoBom)
$cmdSchema = "/c sqlite3 `"$canonicalDbPath`" < `"$schemaTempPath`""
Start-Process -FilePath "cmd.exe" -ArgumentList $cmdSchema -NoNewWindow -Wait
Remove-Item $schemaTempPath -Force

Write-Host "[3/5] Streaming records into SQLite database (5M-row safe)..." -ForegroundColor Green

if (Test-Path $csvTempPath) {
    $importTempPath = Join-Path $OutputDir "temp_import_$timestamp.sql"
    $reader = [System.IO.StreamReader]::new($csvTempPath, [System.Text.Encoding]::UTF8)
    $writer = [System.IO.StreamWriter]::new($importTempPath, $false, $utf8NoBom)
    try {
        $writer.WriteLine("PRAGMA journal_mode = MEMORY;")
        $writer.WriteLine("PRAGMA synchronous = OFF;")
        $writer.WriteLine("PRAGMA temp_store = MEMORY;")
        $writer.WriteLine("PRAGMA cache_size = -200000;")
        $writer.WriteLine("BEGIN TRANSACTION;")

        $imported = 0
        while (($line = $reader.ReadLine()) -ne $null) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $parts = $line.Split("|")
            if ($parts.Count -ge 12) {
                $electorId = $parts[0].Trim()
                if ($electorId -notmatch '^\d+$') { continue }
                $voterName = $parts[1].Replace("'", "''").Trim()
                $lName = $parts[2].Replace("'", "''").Trim()
                $fName = $parts[3].Replace("'", "''").Trim()
                $gender = $parts[4].Replace("'", "''").Trim()
                $dob = $parts[5].Replace("'", "''").Trim()
                $provinceId = 0; [void][int]::TryParse($parts[6].Trim(), [ref]$provinceId)
                $districtId = 0; [void][int]::TryParse($parts[7].Trim(), [ref]$districtId)
                $llgId = 0; [void][int]::TryParse($parts[8].Trim(), [ref]$llgId)
                $wardId = 0; [void][int]::TryParse($parts[9].Trim(), [ref]$wardId)
                $locationId = 0; [void][int]::TryParse($parts[10].Trim(), [ref]$locationId)
                $status = $parts[11].Replace("'", "''").Trim()
                $sevisPassId = if ($parts.Count -gt 12) { $parts[12].Replace("'", "''").Trim() } else { "" }
                $sevisPassStatus = if ($parts.Count -gt 13) { $parts[13].Replace("'", "''").Trim() } else { "" }
                $uploadId = if ($parts.Count -gt 14) { $parts[14].Replace("'", "''").Trim() } else { "" }

                $writer.WriteLine("INSERT OR IGNORE INTO voterslist (electorId, voterName, lName, fName, gender, dob, provinceId, districtId, llgId, wardId, locationId, status, sevisPassId, sevisPassStatus, uploadId) VALUES ($electorId, '$voterName', '$lName', '$fName', '$gender', '$dob', $provinceId, $districtId, $llgId, $wardId, $locationId, '$status', '$sevisPassId', '$sevisPassStatus', '$uploadId');")
                $imported++
                if (($imported % 100000) -eq 0) {
                    $writer.WriteLine("COMMIT;")
                    $writer.WriteLine("BEGIN TRANSACTION;")
                    Write-Host "      Prepared $imported rows..." -ForegroundColor DarkGray
                }
            }
        }
        $writer.WriteLine("COMMIT;")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_ward ON voterslist(wardId);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_district ON voterslist(districtId);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_province ON voterslist(provinceId);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_lname ON voterslist(lName COLLATE NOCASE);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_fname ON voterslist(fName COLLATE NOCASE);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_district_lname ON voterslist(districtId, lName COLLATE NOCASE);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_district_fname ON voterslist(districtId, fName COLLATE NOCASE);")
        $writer.WriteLine("CREATE INDEX IF NOT EXISTS idx_voters_sevispass ON voterslist(sevisPassId);")
        $writer.WriteLine("PRAGMA journal_mode = DELETE;")
    } finally {
        $reader.Dispose()
        $writer.Dispose()
    }

    if ($imported -eq 0) {
        Write-Host "[ERROR] 0 voter rows parsed from SQL export! First 10 lines of CSV:" -ForegroundColor Red
        Get-Content $csvTempPath -TotalCount 10 | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
        Remove-Item $importTempPath -Force -ErrorAction SilentlyContinue
        exit 1
    }

    Write-Host "      Executing SQLite bulk import + indexing ($imported rows)..." -ForegroundColor Gray
    $cmdArgs = "/c sqlite3 `"$canonicalDbPath`" < `"$importTempPath`""
    Start-Process -FilePath "cmd.exe" -ArgumentList $cmdArgs -NoNewWindow -Wait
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
$targetDirs = @($ApiUploadsDir)
$publishFallback = Join-Path $PSScriptRoot "..\..\publish\api\uploads\offline_roll"
if (Test-Path (Join-Path $PSScriptRoot "..\..\publish\api")) {
    $targetDirs += $publishFallback
}
foreach ($extraDir in @("C:\PNGEC\API\uploads\OfflineRolls", "C:\PNGEC\uploads\offline_roll", "C:\PNGEC\uploads\OfflineRolls")) {
    if ((Test-Path $extraDir) -and ($targetDirs -notcontains $extraDir)) {
        $targetDirs += $extraDir
    }
}

foreach ($targetDir in $targetDirs) {
    try {
        if (-not (Test-Path $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        }
        foreach ($srcFile in @($canonicalDbPath, $canonicalZipPath, $checksumFilePath)) {
            $destFile = Join-Path $targetDir (Split-Path $srcFile -Leaf)
            if (Test-Path $destFile) {
                attrib -R $destFile 2>$null
            }
            Copy-Item -Path $srcFile -Destination $destFile -Force
        }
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
