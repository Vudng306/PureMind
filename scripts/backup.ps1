<#
.SYNOPSIS
  Full backup of a local PureMind: the database and the uploaded files, taken together.

.DESCRIPTION
  A database dump alone is not a backup: original PDF/EPUB files and the images extracted from PDFs live on
  disk under the upload dir (backend/uploads), and the database only refers to them by name. This saves both
  into one folder, backups/full-<time>/:

    db.dump         pg_dump custom format, taken inside the db container (docker compose service "db")
    uploads.tar.gz  the upload dir: documents/ (original files), images/<document id>/ (PDF images), avatars/
    manifest.txt    when, the migration version, row counts and sizes, to check a restore against

  Restore with scripts/restore.ps1. The backups/ folder is git-ignored.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\backup.ps1
#>
param(
  # The upload dir the backend uses (UPLOAD_DIR); backend/uploads when the backend runs locally.
  [string]$UploadDir = "",
  # Where the backup folder is made.
  [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $UploadDir) { $UploadDir = Join-Path $root "backend\uploads" }
if (-not $OutDir) { $OutDir = Join-Path $root "backups" }
$compose = Join-Path $root "docker-compose.yml"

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

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$target = Join-Path $OutDir "full-$stamp"
New-Item -ItemType Directory -Force $target | Out-Null
Write-Host "Backing up into $target"

# 1. Database. pg_dump writes inside the container and the file is copied out, because Windows PowerShell
#    would re-encode a binary dump piped through it.
$inside = "/tmp/puremind-$stamp.dump"
Invoke-Db @("pg_dump", "-U", "puremind", "-d", "puremind", "-Fc", "-f", $inside) | Out-Null
$container = (Invoke-Checked "docker compose ps" { docker compose -f $compose ps -q db }).Trim()
Invoke-Checked "docker cp" { docker cp "${container}:$inside" (Join-Path $target "db.dump") } | Out-Null
Invoke-Db @("rm", "-f", $inside) | Out-Null

# 2. Uploaded files.
if (Test-Path $UploadDir) {
  Invoke-Checked "tar" { tar -czf (Join-Path $target "uploads.tar.gz") -C $UploadDir . } | Out-Null
} else {
  Write-Warning "No upload dir at ${UploadDir}: the backup has the database only."
}

# 3. What was saved, to compare after a restore.
$counts = Invoke-Db @(
  "psql", "-U", "puremind", "-d", "puremind", "-At", "-c",
  ("select 'alembic ' || version_num from alembic_version union all " +
   "select 'users ' || count(*) from users union all " +
   "select 'documents ' || count(*) from documents union all " +
   "select 'highlights ' || count(*) from highlights union all " +
   "select 'notebooks ' || count(*) from notebooks")
)
$files = if (Test-Path $UploadDir) { (Get-ChildItem $UploadDir -Recurse -File | Measure-Object).Count } else { 0 }
$images = if (Test-Path "$UploadDir\images") { (Get-ChildItem "$UploadDir\images" -Recurse -File | Measure-Object).Count } else { 0 }
$sizes = Get-ChildItem $target -File | ForEach-Object { "{0} {1:N1} MB" -f $_.Name, ($_.Length / 1MB) }

$manifest = @("taken $(Get-Date -Format o)") + $counts + @("upload files $files", "pdf images $images") + $sizes
$manifest | Set-Content -Encoding utf8 (Join-Path $target "manifest.txt")
$manifest | ForEach-Object { Write-Host "  $_" }
Write-Host "Done: $target"
