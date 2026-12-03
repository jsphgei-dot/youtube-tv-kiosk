# Dot sourced by the HTPC Suite installer, which provides $Files, $Share, Copy-Fresh and Invoke-Probe
$KioskRepo = 'jsphgei-dot/youtube-tv-kiosk'
$KioskAsset = 'youtube-tv-kiosk-windows.zip'
$KioskZip = $env:KIOSK_ZIP

# Stages the kiosk from KIOSK_ZIP or the latest release and keeps the last copy when neither works
function Save-PluginFiles([string]$PluginRoot) {
    Copy-Fresh (Join-Path $PluginRoot 'steam-layout') (Join-Path $Files 'steam-layouts\youtube-tv-kiosk')
    $zip = Join-Path $env:TEMP 'htpc-suite-kiosk.zip'
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    if ($KioskZip) {
        Copy-Item -LiteralPath $KioskZip -Destination $zip
    } elseif (Get-Command gh -ErrorAction SilentlyContinue) {
        $tag = Invoke-Probe gh 'api', "repos/$KioskRepo/releases/latest", '--jq', '.tag_name'
        if ($tag) { Invoke-Probe gh 'release', 'download', "$tag".Trim(), '--repo', $KioskRepo, '--pattern', $KioskAsset, '--output', $zip | Out-Null }
    }
    if (-not (Test-Path -LiteralPath $zip)) {
        try { Invoke-WebRequest "https://github.com/$KioskRepo/releases/latest/download/$KioskAsset" -OutFile $zip -UseBasicParsing } catch { }
    }
    # Without a tag the kiosk is never checked for updates again, so a download without gh asks the API for it
    if (-not $KioskZip -and -not $tag -and (Test-Path -LiteralPath $zip)) {
        try { $tag = (Invoke-RestMethod "https://api.github.com/repos/$KioskRepo/releases/latest" -TimeoutSec 15).tag_name } catch { }
    }
    if (-not (Test-Path -LiteralPath $zip)) {
        Write-Warning 'Could not get the YouTube TV kiosk release (sign in with gh auth login or set KIOSK_ZIP to a file)'
        $script:Notes += "Couldn't download the YouTube TV kiosk, so the last copy was kept"
        return
    }
    # GitHub records a SHA-256 for each release file when it's uploaded, which a download has to match
    if (-not $KioskZip) {
        $wanted = $null
        $where = if ($tag) { "tags/$("$tag".Trim())" } else { 'latest' }
        if (Get-Command gh -ErrorAction SilentlyContinue) {
            $wanted = Invoke-Probe gh 'api', "repos/$KioskRepo/releases/$where", '--jq', ".assets[] | select(.name == `"$KioskAsset`") | .digest"
        }
        if (-not $wanted) {
            try { $wanted = ((Invoke-RestMethod "https://api.github.com/repos/$KioskRepo/releases/$where" -TimeoutSec 15).assets | Where-Object name -eq $KioskAsset).digest } catch { }
        }
        $found = 'sha256:' + (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if (-not $wanted -or "$wanted".Trim() -ne $found) {
            Write-Warning "The YouTube TV kiosk download didn't match its release, so it wasn't used"
            $script:Notes += "Couldn't verify the YouTube TV kiosk download, so the last copy was kept"
            Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
            return
        }
    }
    $unpacked = Join-Path $env:TEMP 'htpc-suite-kiosk'
    Remove-Item -LiteralPath $unpacked -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive -LiteralPath $zip -DestinationPath $unpacked
    $exe = Get-ChildItem -LiteralPath $unpacked -Recurse -Filter 'youtube-tv-kiosk.exe' | Select-Object -First 1
    if ($exe) {
        Copy-Fresh $exe.DirectoryName (Join-Path $Files 'youtube-tv-kiosk\youtube-tv-kiosk')
        # A saved copy of this plugin follows the release, and a checkout is never written to
        $newPlugin = Join-Path $exe.DirectoryName 'kiosk_plugin.py'
        if ($PluginRoot.StartsWith($Share) -and (Test-Path -LiteralPath $newPlugin)) { Copy-Item -LiteralPath $newPlugin -Destination $PluginRoot -Force }
    }
    else {
        Write-Warning 'The kiosk release has no youtube-tv-kiosk.exe'
        $script:Notes += "Couldn't update the YouTube TV kiosk, since its release has no youtube-tv-kiosk.exe"
    }
    # The tray app checks this tag for kiosk updates, and a zip of unknown version is never checked
    $record = Join-Path $Share 'kiosk-source.json'
    if ($exe -and $tag) { [ordered]@{ release = "$tag".Trim() } | ConvertTo-Json | Set-Content -LiteralPath $record -Encoding UTF8 }
    elseif ($exe) { Remove-Item -LiteralPath $record -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $zip, $unpacked -Recurse -Force -ErrorAction SilentlyContinue
}
