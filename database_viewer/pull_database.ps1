<#
.SYNOPSIS
  Safely exports the live Daily Visitor SQLite database (daily_visitor.db)
  from Android app-private storage (or Windows Desktop Documents) into
  frontend_application\database_viewer\daily_visitor.db for VS Code inspection.

.NOTES
  - Never creates an empty or dummy database if export fails.
  - Verifies the SQLite header ("SQLite format 3") before replacing the target file.
  - Note: For cleanest WAL/SHM consistency on Android, close or background
    the app before running this script.
#>

$ErrorActionPreference = "Stop"
$PackageId = "com.example.frontend_application"
$TargetDb = Join-Path $PSScriptRoot "daily_visitor.db"
$WindowsDb = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "daily_visitor.db"

function Test-SqliteHeader {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $false }
    $fileInfo = Get-Item $Path
    if ($fileInfo.Length -lt 100) { return $false }
    $bytes = [System.IO.File]::ReadAllBytes($Path)[0..15]
    $header = [System.Text.Encoding]::ASCII.GetString($bytes)
    return $header.StartsWith("SQLite format 3")
}

function Find-Adb {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $sdkAdb = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"
    if (Test-Path $sdkAdb) { return $sdkAdb }
    return $null
}

function Copy-WithWal {
    param([string]$SourceDb, [string]$DestDb)
    $tmp = "$DestDb.tmp"
    Copy-Item -Path $SourceDb -Destination $tmp -Force
    if (-not (Test-SqliteHeader $tmp)) {
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
        throw "Source file '$SourceDb' is not a valid SQLite database."
    }
    Move-Item -Path $tmp -Destination $DestDb -Force
    foreach ($suffix in @("-wal", "-shm")) {
        $srcExtra = "$SourceDb$suffix"
        $dstExtra = "$DestDb$suffix"
        if (Test-Path $srcExtra) {
            Copy-Item -Path $srcExtra -Destination $dstExtra -Force
        } elseif (Test-Path $dstExtra) {
            Remove-Item -Path $dstExtra -Force
        }
    }
}

# 1. Try connected Android emulator or physical device via ADB
$adb = Find-Adb
if ($adb) {
    $deviceLines = & $adb devices 2>$null | Select-String "^(\S+)\s+device$"
    if ($deviceLines) {
        foreach ($line in $deviceLines) {
            $serial = $line.Matches[0].Groups[1].Value
            Write-Host "Checking Android device ($serial) for $PackageId..." -ForegroundColor Cyan
            $tempDb = "$TargetDb.tmp"
            & cmd /c "`"$adb`" -s $serial exec-out run-as $PackageId cat app_flutter/daily_visitor.db > `"$tempDb`" 2>nul"
            if ($LASTEXITCODE -eq 0 -and (Test-SqliteHeader $tempDb)) {
                Move-Item -Path $tempDb -Destination $TargetDb -Force
                foreach ($suffix in @("-wal", "-shm")) {
                    $tempExtra = "$TargetDb$suffix.tmp"
                    & cmd /c "`"$adb`" -s $serial exec-out run-as $PackageId cat app_flutter/daily_visitor.db$suffix > `"$tempExtra`" 2>nul"
                    if ($LASTEXITCODE -eq 0 -and (Test-Path $tempExtra) -and ((Get-Item $tempExtra).Length -gt 0)) {
                        Move-Item -Path $tempExtra -Destination "$TargetDb$suffix" -Force
                    } else {
                        if (Test-Path $tempExtra) { Remove-Item -Path $tempExtra -Force }
                        if (Test-Path "$TargetDb$suffix") { Remove-Item -Path "$TargetDb$suffix" -Force }
                    }
                }
                $sqliteExe = Join-Path (Split-Path $adb -Parent) "sqlite3.exe"
                if (Test-Path $sqliteExe) {
                    & $sqliteExe $TargetDb "PRAGMA wal_checkpoint(TRUNCATE);" 2>$null | Out-Null
                }
                Write-Host "SUCCESS: Exported live Android database ($serial) to:" -ForegroundColor Green
                Write-Host "  $TargetDb" -ForegroundColor White
                exit 0
            } else {
                if (Test-Path $tempDb) { Remove-Item -Path $tempDb -Force }
            }
        }
        Write-Host "ERROR: Could not export app_flutter/daily_visitor.db from $PackageId on any connected Android device." -ForegroundColor Red
        Write-Host "Make sure the debug app has been installed & launched at least once, then close/background it before pulling." -ForegroundColor Yellow
        exit 1
    }
}

# 2. Fallback: Check Windows Desktop app database
if (Test-Path $WindowsDb) {
    Write-Host "Found Windows app database at: $WindowsDb" -ForegroundColor Cyan
    Copy-WithWal -SourceDb $WindowsDb -DestDb $TargetDb
    Write-Host "SUCCESS: Exported live Windows database to:" -ForegroundColor Green
    Write-Host "  $TargetDb" -ForegroundColor White
    exit 0
}

Write-Host "ERROR: No live daily_visitor.db found on Android device or Windows Documents." -ForegroundColor Red
Write-Host "Launch the Daily Visitor Flutter app at least once first, then re-run .\database_viewer\pull_database.ps1" -ForegroundColor Yellow
exit 1
