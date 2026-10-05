<#
Kiosk-mode YouTube TV interface for a Windows HTPC, launched from Steam Big
Picture. Windows port of the Linux youtube-tv-kiosk.sh.

Differences from the Linux version, and why:
  * Controller input: on Linux, Steam Input's keyboard emulation didn't work
    under KWin/Wayland, so AntiMicroX was required. On Windows, Steam Input's
    keyboard emulation works, so the simplest setup is to give this shortcut a
    Steam Input controller layout that maps to keyboard keys (arrows, Enter,
    Escape). AntiMicroX is still supported: pass -AntiMicroX with the path to
    antimicrox.exe and set Steam Input to "Forced Off" for this shortcut.
  * Sleep inhibit: SetThreadExecutionState instead of systemd-inhibit.
  * No singleton lock cleanup: Windows releases Brave's profile lock when the
    process dies, so a hard kill from Steam can't leave a stale one.
  * Dropped the Linux-only browser flags (X11/Ozone, VA-API, password store).
    Chromium on Windows uses D3D11 hardware video decode by default.

Files live next to this script (uBlock Origin, the AntiMicroX profile) and in
%LOCALAPPDATA%\YouTubeTVKiosk (browser profile, generated extension).
#>
[CmdletBinding()]
param(
    # Brave's brave.exe. Auto-detected from the usual per-user and machine-wide
    # install locations when not given.
    [string]$BravePath,

    # Unpacked uBlock Origin (uBlock0_<ver>.chromium.zip from its GitHub
    # releases). Brave Shields' own lists mostly target the regular youtube.com
    # page and miss some ads on the youtube.com/tv surface. Its filter lists
    # self-update; the extension itself only changes when this folder is
    # replaced with a newer release.
    [string]$UBlockDir,

    # Optional: path to antimicrox.exe, for controller mapping outside Steam Input.
    [string]$AntiMicroX,
    [string]$AntiMicroXProfile
)

# Windows PowerShell 5.1 leaves $PSScriptRoot empty inside param() defaults, so
# the paths next to this script are filled in here instead.
if (-not $UBlockDir) { $UBlockDir = Join-Path $PSScriptRoot 'ublock-origin' }
if (-not $AntiMicroXProfile) { $AntiMicroXProfile = Join-Path $PSScriptRoot 'youtube-tv.gamecontroller.amgp' }

$ErrorActionPreference = 'Stop'

$DataRoot = Join-Path $env:LOCALAPPDATA 'YouTubeTVKiosk'
$ProfileDir = Join-Path $DataRoot 'profile'
$ExtDir = Join-Path $DataRoot 'force-4k-ext'
$AntiMicroXPidFile = Join-Path $DataRoot 'antimicrox.pid'
New-Item -ItemType Directory -Force -Path $ProfileDir, $ExtDir | Out-Null

Add-Type -Namespace YtKiosk -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr lpdwProcessId);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
'@

# Writes text as UTF-8 without a byte order mark: Chromium refuses to load an
# extension whose manifest.json starts with one, and Windows PowerShell's own
# Set-Content -Encoding UTF8 always adds it.
function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}

function Find-Brave {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\Application\brave.exe'),
        (Join-Path $env:ProgramFiles 'BraveSoftware\Brave-Browser\Application\brave.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'BraveSoftware\Brave-Browser\Application\brave.exe')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    throw 'brave.exe not found. Install Brave or pass -BravePath.'
}

# A controller doesn't count as user activity for Windows' idle timer, so just
# watching video would let the display sleep. Hold the display and system awake
# for as long as this script runs, same as any video player.
$ES_CONTINUOUS = [uint32]'0x80000000'
$ES_SYSTEM_REQUIRED = [uint32]'0x00000001'
$ES_DISPLAY_REQUIRED = [uint32]'0x00000002'
[YtKiosk.Native]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED -bor $ES_DISPLAY_REQUIRED) | Out-Null

$antiMicroXProc = $null
try {
    if ($AntiMicroX) {
        # If a previous run got hard-killed before its cleanup could run, stop
        # the AntiMicroX instance it started (by saved PID, never by name, so an
        # AntiMicroX you're running for something else is left alone).
        if (Test-Path -LiteralPath $AntiMicroXPidFile) {
            $stalePid = Get-Content -LiteralPath $AntiMicroXPidFile -ErrorAction SilentlyContinue
            $stale = Get-Process -Id $stalePid -ErrorAction SilentlyContinue
            if ($stale -and $stale.ProcessName -eq 'antimicrox') { Stop-Process -Id $stale.Id -Force }
            Remove-Item -LiteralPath $AntiMicroXPidFile -Force
        }
        $antiMicroXProc = Start-Process -FilePath $AntiMicroX -PassThru `
            -ArgumentList @('--profile', "`"$AntiMicroXProfile`"", '--tray', '--hidden')
        Set-Content -LiteralPath $AntiMicroXPidFile -Value $antiMicroXProc.Id
    }

    # This extension forces the player to the highest quality available per
    # video, skips sponsor segments via SponsorBlock, and skips ads that
    # uBlock Origin can't strip on the TV surface. Rebuilt on every launch from
    # inject.js next to this script (shared/inject.js in the repo). See the
    # comments inside it.
    #
    # Note: it reports AV1 as unsupported, because the laptop this was written
    # for (AMD Renoir) has no AV1 hardware decode. On a machine whose GPU does
    # (check with a tool like DXVA Checker), that block can be removed.
    Write-Utf8NoBom (Join-Path $ExtDir 'manifest.json') @'
{
  "manifest_version": 3,
  "name": "Force YouTube Highest Quality + SponsorBlock + Ad Skip",
  "version": "1.5",
  "content_scripts": [
    {
      "matches": ["https://www.youtube.com/*"],
      "js": ["inject.js"],
      "run_at": "document_start",
      "world": "MAIN",
      "all_frames": true
    }
  ]
}
'@

    # One-time token the exit popup puts in the page title to ask this script
    # to close Brave (see the exit combo section in inject.js). Random per
    # launch, so no page or video title can trigger it by accident.
    $ExitToken = 'ytkiosk-exit-' + [guid]::NewGuid().ToString('N')

    $injectSource = Join-Path $PSScriptRoot 'inject.js'
    if (-not (Test-Path -LiteralPath $injectSource)) { $injectSource = Join-Path $PSScriptRoot '..\shared\inject.js' }
    $injectJs = [System.IO.File]::ReadAllText($injectSource)
    Write-Utf8NoBom (Join-Path $ExtDir 'inject.js') $injectJs.Replace('__YTKIOSK_EXIT_TOKEN__', $ExitToken)

    $extensions = $ExtDir
    if (Test-Path -LiteralPath (Join-Path $UBlockDir 'manifest.json')) {
        $extensions = "$ExtDir,$UBlockDir"
    } else {
        Write-Warning "uBlock Origin not found at $UBlockDir; launching without it."
    }

    # youtube.com/tv only renders its TV UI for a user agent it recognizes as a
    # real TV or console app. This one claims a PS4 (Cobalt), a device class
    # with proper VP9 hardware decode: an older Samsung Tizen UA capped every
    # 60fps video at 720p. Keep this string stable: switching the TV identity
    # back and forth on one Google account can get TV playback throttled.
    $braveArgs = @(
        '--kiosk',
        "--load-extension=`"$extensions`"",
        "--disable-extensions-except=`"$extensions`"",
        "--user-data-dir=`"$ProfileDir`"",
        '--user-agent="Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; youtube-tv-kiosk/1.0"',
        '--autoplay-policy=no-user-gesture-required',
        '--no-first-run',
        '--disable-features=TranslateUI',
        'https://www.youtube.com/tv'
    )
    # Brave gets stopped outright when Steam ends the game, and sometimes on
    # exit (see below), which it records as a crash and answers with a
    # "restore pages" prompt on the next launch. Mark the last exit as normal.
    $prefsFile = Join-Path $ProfileDir 'Default\Preferences'
    if (Test-Path -LiteralPath $prefsFile) {
        $prefs = [System.IO.File]::ReadAllText($prefsFile)
        $fixed = $prefs -replace '"exit_type":\s*"[^"]*"', '"exit_type":"Normal"'
        if ($fixed -ne $prefs) { Write-Utf8NoBom $prefsFile $fixed }
    }

    # Always start with just the YouTube TV tab: delete the saved session
    # (open tabs and windows) so Brave has nothing to restore. Sign-in,
    # cookies and settings live elsewhere in the profile and are kept.
    foreach ($session in 'Sessions', 'Current Session', 'Current Tabs', 'Last Session', 'Last Tabs') {
        Remove-Item -LiteralPath (Join-Path $ProfileDir "Default\$session") -Recurse -Force -ErrorAction SilentlyContinue
    }

    if (-not $BravePath) { $BravePath = Find-Brave }
    $brave = Start-Process -FilePath $BravePath -ArgumentList $braveArgs -PassThru

    # Big Picture can keep foreground focus even after the kiosk window appears
    # on top, which silently sends controller key presses to Steam instead.
    # Windows only lets the foreground app hand off focus, so briefly attach to
    # its input queue to make the switch.
    for ($i = 0; $i -lt 30; $i++) {
        $brave.Refresh()
        if ($brave.HasExited) { break }
        $hwnd = $brave.MainWindowHandle
        if ($hwnd -ne [IntPtr]::Zero) {
            $fg = [YtKiosk.Native]::GetForegroundWindow()
            $fgThread = [YtKiosk.Native]::GetWindowThreadProcessId($fg, [IntPtr]::Zero)
            $myThread = [YtKiosk.Native]::GetCurrentThreadId()
            [YtKiosk.Native]::AttachThreadInput($myThread, $fgThread, $true) | Out-Null
            [YtKiosk.Native]::ShowWindow($hwnd, 9) | Out-Null  # SW_RESTORE
            [YtKiosk.Native]::SetForegroundWindow($hwnd) | Out-Null
            [YtKiosk.Native]::AttachThreadInput($myThread, $fgThread, $false) | Out-Null
            break
        }
        Start-Sleep -Milliseconds 500
    }

    # Wait for the kiosk to close, watching for the exit popup's token in the
    # window title. Brave sometimes ignores a plain close request, so it's
    # stopped outright if it hasn't exited after a few seconds.
    while (-not $brave.HasExited) {
        $brave.Refresh()
        if ($brave.MainWindowTitle -like "*$ExitToken*") {
            $brave.CloseMainWindow() | Out-Null
            if (-not $brave.WaitForExit(5000)) {
                Stop-Process -Id $brave.Id -Force -ErrorAction SilentlyContinue
            }
            break
        }
        Start-Sleep -Milliseconds 500
    }
    $brave.WaitForExit()
}
finally {
    if ($antiMicroXProc -and -not $antiMicroXProc.HasExited) {
        Stop-Process -Id $antiMicroXProc.Id -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $AntiMicroXPidFile -Force -ErrorAction SilentlyContinue
    [YtKiosk.Native]::SetThreadExecutionState($ES_CONTINUOUS) | Out-Null
}
