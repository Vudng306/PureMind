<#
.SYNOPSIS
  Restore a full backup made by scripts/backup.ps1: the database and the uploaded files together.

.DESCRIPTION
  Replaces what the database holds with the dump (pg_restore --clean), and puts the backup's files in the
  upload dir. The upload dir as it was is not deleted: it is moved aside to <upload dir>.before-<time>, to be
  removed by hand once the restore is checked. Stop the backend first, so nothing writes in between.

  -Database and -UploadDir restore somewhere else instead, to try a backup without touching the real data.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\restore.ps1 -Backup backups\full-20261128-101500
#>
param(
  [Parameter(Mandatory = $true)][string]$Backup,
  [string]$Database = "puremind",
  [string]$UploadDir = "",
  # Do not ask before replacing.
  [switch]$Yes
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $UploadDir) { $UploadDir = Join-Path $root "backend\uploads" }
$compose = Join-Path $root "docker-compose.yml"
$Backup = (Resolve-Path $Backup).Path
$dump = Join-Path $Backup "db.dump"
$files = Join-Path $Backup "uploads.tar.gz"
if (-not (Test-Path $dump)) { throw "No db.dump in $Backup" }

function Invoke-Checked {
  param([string]$What, [scriptblock]$Run)
  # Windows PowerShell turns any stderr line of a native command into an error under "Stop"; the exit code
  # is what says whether it failed.
  $ErrorActionPreference = "Continue"
  $output = & $Run
  if ($LASTEXITCODE -ne 0) { throw "$What failed (exit $LASTEXITCODE)" }
  $output
}

function Invoke-Db {
  param([string[]]$Arguments)
  Invoke-Checked "docker compose exec db $($Arguments[0])" { docker compose -f $compose exec -T db @Arguments }
}

Write-Host "Backup:   $Backup"
if (Test-Path (Join-Path $Backup "manifest.txt")) { Get-Content (Join-Path $Backup "manifest.txt") | ForEach-Object { Write-Host "  $_" } }
Write-Host "Database: $Database (its current contents are replaced)"
Write-Host "Files:    $UploadDir (moved aside, then replaced)"
if (-not $Yes) {
  $answer = Read-Host "Restore? Type yes"
  if ($answer -ne "yes") { Write-Host "Nothing changed."; exit 1 }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"

# 1. Database. A database other than the app's own is made when missing.
$exists = Invoke-Db @("psql", "-U", "puremind", "-d", "postgres", "-At", "-c", "select 1 from pg_database where datname = '$($Database -replace "'", "''")'")
if (-not $exists) { Invoke-Db @("createdb", "-U", "puremind", $Database) | Out-Null }
$inside = "/tmp/puremind-restore-$stamp.dump"
$container = (Invoke-Checked "docker compose ps" { docker compose -f $compose ps -q db }).Trim()
Invoke-Checked "docker cp" { docker cp $dump "${container}:$inside" } | Out-Null
try {
  Invoke-Db @("pg_restore", "-U", "puremind", "-d", $Database, "--clean", "--if-exists", "--no-owner", "--single-transaction", "--exit-on-error", $inside) | Out-Null
} finally {
  Invoke-Db @("rm", "-f", $inside) | Out-Null
}

# 2. Files.
if (Test-Path $UploadDir) {
  $aside = "$UploadDir.before-$stamp"
  Move-Item $UploadDir $aside
  Write-Host "Previous files kept at $aside"
}
New-Item -ItemType Directory -Force $UploadDir | Out-Null
if (Test-Path $files) {
  Invoke-Checked "tar" { tar -xzf $files -C $UploadDir } | Out-Null
} else {
  Write-Warning "The backup has no uploads.tar.gz: the upload dir is left empty."
}

$counts = Invoke-Db @(
  "psql", "-U", "puremind", "-d", $Database, "-At", "-c",
  ("select 'alembic ' || version_num from alembic_version union all " +
   "select 'users ' || count(*) from users union all " +
   "select 'documents ' || count(*) from documents union all " +
   "select 'highlights ' || count(*) from highlights union all " +
   "select 'notebooks ' || count(*) from notebooks")
)
$restored = (Get-ChildItem $UploadDir -Recurse -File | Measure-Object).Count
Write-Host "Restored (compare with the manifest above):"
$counts + @("upload files $restored") | ForEach-Object { Write-Host "  $_" }
