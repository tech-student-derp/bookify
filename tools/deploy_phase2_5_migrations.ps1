<#
.SYNOPSIS
  Hardened controlled one-at-a-time deployment runner for Bookify's 14 Phase 2.5 migrations.

.DESCRIPTION
  - Defaults to Dry-Run mode (no database connection, no writes).
  - Target is strictly locked to localhost:3306, schema bookify (no host/port/schema overrides).
  - Verifies pre-deployment backup exists and is non-empty.
  - Verifies all 14 migration files against pinned SHA-256 hashes before any execution.
  - In -Execute mode, verifies live connection identity (@@port=3306, DATABASE()='bookify')
    via read-only query before applying migration 1.
  - Applies one migration at a time, captures native stderr/stdout without premature throws,
    logs completed/failed/partial-commit status, and stops immediately on first error.
#>
[CmdletBinding()]
param(
  [switch]$Execute,
  [string]$ConfirmAuthorization = ""
)

$ErrorActionPreference = "Stop"

# Strictly locked target (no host, port, or schema overrides allowed)
$TargetHost = "localhost"
$TargetPort = 3306
$TargetDb   = "bookify"
$TargetUser = "root"
$TargetPass = if ($env:BOOKIFY_DB_PASS) { $env:BOOKIFY_DB_PASS } else { "" }
$MysqlExe   = "C:\xampp\mysql\bin\mysql.exe"

$repoRoot      = Split-Path -Parent $PSScriptRoot
$backupPath    = Join-Path $repoRoot "database\backups\bookify_pre_phase2_5_20261201_121500.sql"
$migrationsDir = Join-Path $repoRoot "database\migrations"
$logDir        = Join-Path $repoRoot "database\backups\deploy_logs"

# Pinned SHA-256 manifest for the 14 reviewed Phase 2.5 migrations (never auto-regenerated)
$manifest = @(
  @{ Name = "2026_11_30_phase2_5b_1_zone_rules.sql";                                   Sha256 = "2731FE5E8F9D93442E2997CEBC6D8D28F438EEEDA260BD2B38C80FE5F32A7CF0" },
  @{ Name = "2026_11_30_phase2_5b_2_shipments_and_destinations.sql";                   Sha256 = "490F2054A739A80F3A328CB2343F135129C438CEC9A32406B197F499C3C06F3C" },
  @{ Name = "2026_11_30_phase2_5c_1_staff_capabilities.sql";                           Sha256 = "F16DD76D4E3D1C9D093F4A4A86A70F972D89904DA812665D92B891E3D81FB6C1" },
  @{ Name = "2026_11_30_phase2_5c_2_assignments_and_status_history.sql";               Sha256 = "0C5C3B45BC4DCBEDB847375A115D5709CA6B96758DC796F2FE26FB386F97E49D" },
  @{ Name = "2026_11_30_phase2_5c_3_attempts_and_exceptions.sql";                      Sha256 = "B6860882687D5739A0BCA2A3DAED1AC343B0D43516C91BA27FA73B9D618FE739" },
  @{ Name = "2026_11_30_phase2_5d_1_cod_accounts_and_adjustments.sql";                Sha256 = "9094591DD9380CAE10C47C17DA3E1119C141B4D2FCC8E28C93FA1281E9E19BE4" },
  @{ Name = "2026_11_30_phase2_5d_2_collection_and_remittance.sql";                   Sha256 = "AB02986FB25D45348F1A50CD1E9207DC1A7F8C77FD9909C496E8455FBB3DCAD5" },
  @{ Name = "2026_11_30_phase2_5d_3_refund_obligations.sql";                          Sha256 = "17D811D18146B9AF246A6BF791DF72B41E98BE905FF86D2163BE3C4BF5C85D9C" },
  @{ Name = "2026_11_30_phase2_5d_4_immutable_ledgers.sql";                           Sha256 = "42D1C71A64B8F3242E2B8F8A0CDED245A31153B290A576A2C634642FA2B89E0C" },
  @{ Name = "2026_12_01_phase2_5d_remediation_1_collection_allocation_integrity.sql"; Sha256 = "4D5C49B51ECE60299C11559EB7D90B34FC82A0C290EEA0E837CA3E220900EF0F" },
  @{ Name = "2026_12_01_phase2_5d_remediation_2_driver_remittance_integrity.sql";     Sha256 = "0721E2F3EE170B33412911734423197F958443AE9FF09CB9E9FDA3176EBBEA7C" },
  @{ Name = "2026_12_01_phase2_5d_remediation_3_refund_integrity.sql";                Sha256 = "9701C4E73CDE83B2BB929AFB634A697455AD3FB16E022CAB65D1BC9EFDB223B3" },
  @{ Name = "2026_12_01_phase2_5d_remediation_4_cod_account_adjustment_integrity.sql";Sha256 = "B26F1B1AE0EB26CC8131BA4E38E7AA67304B12FAE7C1CACEDB27DF988E31AB33" },
  @{ Name = "2026_12_01_phase2_5d_remediation_5_concurrency_and_sync_fixes.sql";      Sha256 = "D0BF05BFAF490E98F9810D4AAF0C02010771B99E5C10021A5D0584C25FE51211" }
)

function Invoke-NativeMysql {
  param(
    [string]$Executable,
    [string[]]$Arguments,
    [string]$InputSql
  )
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    $out = $InputSql | & $Executable @Arguments 2>&1
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prevPref
  }
  return [PSCustomObject]@{
    ExitCode = $code
    Output   = (($out | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine).Trim()
  }
}

# 1. Verify pre-deployment backup exists and is non-empty
if (-not (Test-Path -LiteralPath $backupPath)) {
  Write-Error "ABORTED: Pre-deployment backup not found: $backupPath"
  exit 1
}
$backupItem = Get-Item -LiteralPath $backupPath
if ($backupItem.Length -le 0) {
  Write-Error "ABORTED: Pre-deployment backup is empty: $backupPath"
  exit 1
}

# 2. Verify all 14 migration files exist, are non-empty, and match pinned SHA-256 hashes
$resolved = @()
foreach ($entry in $manifest) {
  $full = Join-Path $migrationsDir $entry.Name
  if (-not (Test-Path -LiteralPath $full)) {
    Write-Error "ABORTED: Required migration file missing: $full"
    exit 1
  }
  $item = Get-Item -LiteralPath $full
  if ($item.Length -le 0) {
    Write-Error "ABORTED: Required migration file is empty: $full"
    exit 1
  }
  $actualHash = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToUpperInvariant()
  $expectedHash = $entry.Sha256.ToUpperInvariant()
  if ($actualHash -ne $expectedHash) {
    Write-Error ("ABORTED: SHA-256 mismatch on {0}. Expected={1}, Actual={2}" -f $entry.Name, $expectedHash, $actualHash)
    exit 1
  }
  $resolved += [PSCustomObject]@{
    Name   = $entry.Name
    Path   = $full
    Size   = $item.Length
    Sha256 = $actualHash
  }
}

Write-Host "=== Bookify Phase 2.5 Controlled Migration Runner ==="
Write-Host ("Locked target   : {0}:{1}/{2}" -f $TargetHost, $TargetPort, $TargetDb)
Write-Host ("Backup verified : {0} ({1} bytes)" -f $backupItem.FullName, $backupItem.Length)
Write-Host ("Manifest check  : {0}/14 files verified against pinned SHA-256 hashes" -f $resolved.Count)

if (-not $Execute) {
  Write-Host "Mode            : DRY-RUN (no database connection or writes)"
  $idx = 0
  foreach ($m in $resolved) {
    $idx++
    Write-Host ("  [{0:D2}/{1:D2}] {2} ({3} bytes, sha256:{4})" -f $idx, $resolved.Count, $m.Name, $m.Size, $m.Sha256)
  }
  Write-Host "Dry-run passed. To execute, pass -Execute -ConfirmAuthorization `"DEPLOY-PHASE-2.5`"."
  exit 0
}

if ($ConfirmAuthorization -ne "DEPLOY-PHASE-2.5") {
  Write-Error "ABORTED: Execution requires -ConfirmAuthorization `"DEPLOY-PHASE-2.5`"."
  exit 1
}

if (-not (Test-Path -LiteralPath $MysqlExe)) {
  Write-Error "ABORTED: MariaDB client not found: $MysqlExe"
  exit 1
}

New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile = Join-Path $logDir ("phase2_5_deploy_{0}.log" -f $stamp)

function Write-DeployLog {
  param([string]$Message)
  $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
  Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8
  Write-Host $line
}

$mysqlArgs = @("-h", $TargetHost, "-P", $TargetPort.ToString(), "-u", $TargetUser, "--default-character-set=utf8mb4")
if ($TargetPass -ne "") {
  $mysqlArgs += ("-p" + $TargetPass)
}
$mysqlArgs += $TargetDb

Write-DeployLog ("START target={0}:{1}/{2} backup={3} ({4} bytes)" -f $TargetHost, $TargetPort, $TargetDb, $backupItem.Name, $backupItem.Length)
Write-DeployLog "NOTE: MariaDB 10.4 DDL commits implicitly per statement; no automatic multi-file rollback."

# 3. Read-only connection identity verification before migration 1
$idRes = Invoke-NativeMysql -Executable $MysqlExe -Arguments ($mysqlArgs + @("-N", "-B")) -InputSql "SET SESSION TRANSACTION READ ONLY; SELECT @@port, DATABASE();"
if ($idRes.ExitCode -ne 0) {
  Write-DeployLog ("ABORTED: Read-only target identity check failed (exit={0}): {1}" -f $idRes.ExitCode, $idRes.Output)
  exit 1
}
$parts = ($idRes.Output -split "\s+") | Where-Object { $_ -ne "" }
if ($parts.Count -lt 2 -or $parts[0] -ne $TargetPort.ToString() -or $parts[1] -ne $TargetDb) {
  Write-DeployLog ("ABORTED: Target identity mismatch. Expected={0}/{1}, Actual={2}" -f $TargetPort, $TargetDb, $idRes.Output)
  exit 1
}
Write-DeployLog ("IDENTITY_VERIFIED port={0} database={1}" -f $parts[0], $parts[1])

$completedNames = @()
$total = $resolved.Count

for ($i = 0; $i -lt $total; $i++) {
  $m = $resolved[$i]
  $step = $i + 1
  Write-DeployLog ("[{0:D2}/{1:D2}] STARTED {2} (sha256:{3})" -f $step, $total, $m.Name, $m.Sha256)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()

  $sqlContent = Get-Content -LiteralPath $m.Path -Raw -Encoding UTF8
  $res = Invoke-NativeMysql -Executable $MysqlExe -Arguments $mysqlArgs -InputSql $sqlContent
  $sw.Stop()

  if ($res.ExitCode -ne 0) {
    Write-DeployLog ("[{0:D2}/{1:D2}] FAILED_FILE={2} STARTED=YES COMPLETED=NO EXIT={3} ELAPSED={4:N2}s" -f $step, $total, $m.Name, $res.ExitCode, $sw.Elapsed.TotalSeconds)
    Write-DeployLog ("[{0:D2}/{1:D2}] SQL_OUTPUT: {2}" -f $step, $total, $res.Output)
    Write-DeployLog ("PARTIAL_COMMIT_RISK: YES - MariaDB 10.4 DDL commits implicitly; statements in {0} before the error and all {1} previously completed migration(s) may be committed." -f $m.Name, $completedNames.Count)
    Write-DeployLog ("COMPLETED_BEFORE_FAILURE ({0}): {1}" -f $completedNames.Count, ($completedNames -join ", "))
    Write-DeployLog ("MANUAL_RECOVERY_REQUIRED: YES - Do NOT retry, skip, or resume. Inspect {0} and manually restore from verified backup {1}." -f $logFile, $backupItem.FullName)
    exit 1
  }

  $completedNames += $m.Name
  Write-DeployLog ("[{0:D2}/{1:D2}] COMPLETED {2} (elapsed={3:N2}s)" -f $step, $total, $m.Name, $sw.Elapsed.TotalSeconds)
}

Write-DeployLog ("SUMMARY: SUCCESS. All {0}/{1} Phase 2.5 migrations applied cleanly. Log: {2}" -f $completedNames.Count, $total, $logFile)
exit 0
