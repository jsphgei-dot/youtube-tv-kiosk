# Brings in the kiosk's files. HTPC Suite's windows\install.ps1 runs this with its own functions and variables
$KioskRepo = 'jsphgei-dot/youtube-tv-kiosk'
$KioskAsset = 'youtube-tv-kiosk-windows.zip'

# Downloads the latest kiosk release with the GitHub token Git keeps and returns its tag, never asking for a sign in
function Get-KioskWithGit([string]$To) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $null }
    $saved = $env:GIT_TERMINAL_PROMPT, $env:GCM_INTERACTIVE
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    try {
        $cred = "protocol=https`nhost=github.com`n`n" | git credential fill 2>$null
        $token = "$($cred | Where-Object { $_ -like 'password=*' } | Select-Object -First 1)" -replace '^password=', ''
        if (-not $token) { return $null }
        $headers = @{ Authorization = "Bearer $token"; 'User-Agent' = 'htpc-suite' }
        $release = Invoke-RestMethod "https://api.github.com/repos/$KioskRepo/releases/latest" -Headers $headers -TimeoutSec 15
        $script:KioskRelease = $release
        $asset = $release.assets | Where-Object { $_.name -eq $KioskAsset } | Select-Object -First 1
        if (-not $asset) { return $null }
        $headers.Accept = 'application/octet-stream'
        Invoke-WebRequest $asset.url -Headers $headers -OutFile $To -UseBasicParsing
        return $release.tag_name
    } catch {
        Remove-Item -LiteralPath $To -Force -ErrorAction SilentlyContinue
        return $null
    } finally {
        $env:GIT_TERMINAL_PROMPT, $env:GCM_INTERACTIVE = $saved
    }
}

# Stages the kiosk from $env:KIOSK_ZIP or the latest release, and stops when neither works so the last copy stays
function Save-Kiosk {
    $zip = Join-Path $env:TEMP 'htpc-suite-kiosk.zip'
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    $script:KioskRelease = $null
    if ($env:KIOSK_ZIP) {
        Copy-Item -LiteralPath $env:KIOSK_ZIP -Destination $zip
    } elseif (Get-Command gh -ErrorAction SilentlyContinue) {
        $tag = Invoke-Probe gh 'api', "repos/$KioskRepo/releases/latest", '--jq', '.tag_name'
        if ($tag) { Invoke-Probe gh 'release', 'download', "$tag".Trim(), '--repo', $KioskRepo, '--pattern', $KioskAsset, '--output', $zip | Out-Null }
    }
    if (-not (Test-Path -LiteralPath $zip)) { $tag = Get-KioskWithGit $zip }
    if (-not (Test-Path -LiteralPath $zip)) {
        try { Invoke-WebRequest "https://github.com/$KioskRepo/releases/latest/download/$KioskAsset" -OutFile $zip -UseBasicParsing } catch { }
    }
    # Without a tag the kiosk is never checked for updates again, so a download without gh asks the API for it
    if (-not $env:KIOSK_ZIP -and -not $tag -and (Test-Path -LiteralPath $zip)) {
        try { $tag = (Invoke-RestMethod "https://api.github.com/repos/$KioskRepo/releases/latest" -TimeoutSec 15).tag_name } catch { }
    }
    if (-not (Test-Path -LiteralPath $zip)) {
        throw 'could not get the YouTube TV kiosk release (sign in to GitHub in Git or with gh auth login, or set KIOSK_ZIP)'
    }
    # GitHub records a SHA-256 for each release file when it's uploaded, which a download has to match
    if (-not $env:KIOSK_ZIP) {
        $release = $script:KioskRelease
        $where = if ($tag) { "tags/$("$tag".Trim())" } else { 'latest' }
        if (-not $release -and (Get-Command gh -ErrorAction SilentlyContinue)) {
            $json = Invoke-Probe gh 'api', "repos/$KioskRepo/releases/$where"
            if ($json) { try { $release = $json | ConvertFrom-Json } catch { } }
        }
        if (-not $release) {
            try { $release = Invoke-RestMethod "https://api.github.com/repos/$KioskRepo/releases/$where" -TimeoutSec 15 } catch { }
        }
        $wanted = ($release.assets | Where-Object name -eq $KioskAsset).digest
        $found = 'sha256:' + (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if (-not $wanted -or "$wanted".Trim() -ne $found) {
            Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
            throw "the YouTube TV kiosk download didn't match its release, so it wasn't used"
        }
    }
    $unpacked = Join-Path $env:TEMP 'htpc-suite-kiosk'
    Remove-Item -LiteralPath $unpacked -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive -LiteralPath $zip -DestinationPath $unpacked
    $exe = Get-ChildItem -LiteralPath $unpacked -Recurse -Filter 'youtube-tv-kiosk.exe' | Select-Object -First 1
    if (-not $exe) { throw 'the kiosk release has no youtube-tv-kiosk.exe' }
    Copy-Fresh $exe.DirectoryName (Join-Path $Files 'youtube-tv-kiosk\youtube-tv-kiosk')
    # The add-on itself comes with the release, and an older release without it leaves this copy in place
    $newer = Join-Path $exe.DirectoryName 'suite'
    if (Test-Path -LiteralPath $newer) { Copy-Item -Path (Join-Path $newer '*') -Destination $PSScriptRoot -Recurse -Force }
    # The tray app checks this tag for kiosk updates, and a zip of unknown version is never checked
    $record = Join-Path $Share 'kiosk-source.json'
    if ($tag) { [ordered]@{ release = "$tag".Trim() } | ConvertTo-Json | Set-Content -LiteralPath $record -Encoding UTF8 }
    else { Remove-Item -LiteralPath $record -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $zip, $unpacked -Recurse -Force -ErrorAction SilentlyContinue
}

Save-Kiosk
