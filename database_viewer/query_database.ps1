<#
.SYNOPSIS
  Runs clean SQLite inspection queries against the exported
  frontend_application\database_viewer\daily_visitor.db using sqlite3.exe.

.PARAMETER PullFirst
  If set, runs pull_database.ps1 first to refresh the snapshot from the connected phone.
#>
param(
    [switch]$PullFirst
)

$ErrorActionPreference = "Stop"

if ($PullFirst) {
    & (Join-Path $PSScriptRoot "pull_database.ps1")
}

$DbPath = Join-Path $PSScriptRoot "daily_visitor.db"
if (-not (Test-Path $DbPath)) {
    Write-Host "ERROR: $DbPath not found. Run .\database_viewer\pull_database.ps1 first." -ForegroundColor Red
    exit 1
}

$SqliteCmd = Get-Command sqlite3 -ErrorAction SilentlyContinue
$SqliteExe = if ($SqliteCmd) { $SqliteCmd.Source } else { $null }
if (-not $SqliteExe) {
    $SdkSqlite = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\sqlite3.exe"
    if (Test-Path $SdkSqlite) { $SqliteExe = $SdkSqlite }
}
if (-not $SqliteExe) {
    Write-Host "ERROR: sqlite3.exe not found on PATH or in Android SDK platform-tools." -ForegroundColor Red
    exit 1
}

Write-Host "=== 1. ALL TABLES ===" -ForegroundColor Cyan
& $SqliteExe $DbPath ".tables"

Write-Host "`n=== 2. USERS ===" -ForegroundColor Cyan
& $SqliteExe -header -column $DbPath "SELECT user_id, user_name, user_email, contact_no, role, service_name FROM Users ORDER BY user_id DESC;"

Write-Host "`n=== 3. ADDRESSES ===" -ForegroundColor Cyan
& $SqliteExe -header -column $DbPath "SELECT address_id, user_id, city, area, latitude, longitude FROM Addresses ORDER BY address_id DESC;"

Write-Host "`n=== 4. ROW COUNTS (ALL 23 TABLES) ===" -ForegroundColor Cyan
$CountsSql = (Join-Path $PSScriptRoot "queries\03_row_counts.sql") -replace '\\', '/'
& $SqliteExe -header -column $DbPath ".read $CountsSql"

Write-Host "`n=== 5. INTEGRITY & FOREIGN KEY CHECK ===" -ForegroundColor Cyan
& $SqliteExe $DbPath "PRAGMA integrity_check;" "PRAGMA foreign_key_check;"
