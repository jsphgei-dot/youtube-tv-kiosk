# Adds the YouTube TV kiosk to HTPC Suite on this PC. Run it from a checkout or an unpacked release
# A suite from before add-ons keeps its own kiosk and uses this one after its next update
$ErrorActionPreference = 'Stop'
$Share = Join-Path $env:LOCALAPPDATA 'htpc-suite'
$source = Join-Path $Share 'source.json'
if (-not (Test-Path -LiteralPath $source)) { throw 'Install HTPC Suite first' }
$dest = Join-Path $Share 'add-ons\youtube-tv-kiosk'
if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot '*') -Destination $dest -Recurse -Force
if (-not (Test-Path -LiteralPath (Join-Path $Share 'add_ons.py'))) {
    Write-Host 'Added. This HTPC Suite is from before add-ons, so the add-on takes over at its next update'
    return
}
$suite = (Get-Content -LiteralPath $source -Raw -Encoding UTF8 | ConvertFrom-Json).repo
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $suite 'windows\install.ps1') @args
exit $LASTEXITCODE
