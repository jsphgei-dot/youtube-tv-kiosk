# Windows launcher for the YouTube TV kiosk started from Steam Big Picture
# Uses Steam Input or AntiMicroX and keeps its data in LOCALAPPDATA YouTubeTVKiosk
[CmdletBinding()]
param(
    # Brave's brave.exe. Auto-detected from the usual per-user and machine-wide
    # install locations when not given.
    [string]$BravePath,

    # Unpacked uBlock Origin release folder which catches TV interface ads Brave Shields misses
    [string]$UBlockDir,

    # antimicrox.exe, which maps the controller to keys while the kiosk runs. Found
    # in its usual install folders or on PATH when not given, like the Linux launcher
    # always starting it. Set Steam Input to Forced Off so it sees the controller.
    [string]$AntiMicroX,
    [string]$AntiMicroXProfile,

    # Leaves AntiMicroX off, for a Steam Input layout that maps the keys instead
    [switch]$NoAntiMicroX,

    # Percent of frames dropped over 10 seconds that triggers a quality fallback and 0 turns the check off
    [ValidateRange(0, 100)][double]$DroppedFramePercent = 20,

    # Rebuffers within a minute that trigger a quality fallback and 0 turns the check off
    [ValidateRange(0, 100)][int]$RebufferLimit = 3,

    # Highest quality to request such as 1080 for slower connections and unset means the best available
    [ValidateSet('2160', '1440', '1080', '720', '480', '360')][string]$MaxQuality,

    # SponsorBlock categories to skip as a comma separated list
    [ValidateScript({ -not ($_ -split ',' | Where-Object { $_ -notin 'sponsor', 'selfpromo', 'interaction', 'intro', 'outro', 'preview', 'hook', 'filler', 'music_offtopic' }) })][string]$SponsorBlockCategories = 'sponsor',

    # Days a saved quality fallback lasts and 0 keeps it for good
    [ValidateRange(0, 3650)][int]$FallbackDays = 1
)

# Windows PowerShell 5.1 leaves $PSScriptRoot empty inside param() defaults, so
# the paths next to this script are filled in here instead.
if (-not $UBlockDir) { $UBlockDir = Join-Path $PSScriptRoot 'ublock-origin' }
if (-not $AntiMicroXProfile) { $AntiMicroXProfile = Join-Path $PSScriptRoot 'youtube-tv.gamecontroller.amgp' }
if ($NoAntiMicroX) {
    $AntiMicroX = $null
} elseif (-not $AntiMicroX) {
    $AntiMicroX = @(
        (Join-Path $env:ProgramFiles 'AntiMicroX\bin\antimicrox.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'AntiMicroX\bin\antimicrox.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\AntiMicroX\bin\antimicrox.exe'),
        (Get-Command antimicrox.exe -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}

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

# Writes UTF-8 without a BOM since Chromium rejects a manifest that starts with one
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

# Keeps the display and system awake while the kiosk runs
$ES_CONTINUOUS = [uint32]'0x80000000'
$ES_SYSTEM_REQUIRED = [uint32]'0x00000001'
$ES_DISPLAY_REQUIRED = [uint32]'0x00000002'
[YtKiosk.Native]::SetThreadExecutionState($ES_CONTINUOUS -bor $ES_SYSTEM_REQUIRED -bor $ES_DISPLAY_REQUIRED) | Out-Null

$antiMicroXProc = $null
try {
    if ($AntiMicroX) {
        # Stops the AntiMicroX a killed run left behind using its saved PID only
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

    # Extension rebuilt on every launch from inject.js next to this script or in the repo shared folder
    Write-Utf8NoBom (Join-Path $ExtDir 'manifest.json') @'
{
  "manifest_version": 3,
  "name": "Force YouTube Highest Quality + SponsorBlock + Ad Skip",
  "version": "1.7",
  "permissions": ["declarativeNetRequest"],
  "host_permissions": ["https://sponsor.ajay.app/*", "<all_urls>"],
  "declarative_net_request": {
    "rule_resources": [{ "id": "client-hints", "enabled": true, "path": "client-hints-rules.json" }]
  },
  "content_scripts": [
    {
      "matches": ["https://www.youtube.com/*"],
      "js": ["client-hints.js", "inject.js"],
      "run_at": "document_start",
      "world": "MAIN",
      "all_frames": true
    },
    {
      "matches": ["https://www.youtube.com/*"],
      "js": ["sponsorblock-bridge.js"],
      "run_at": "document_start",
      "all_frames": true
    }
  ],
  "background": { "service_worker": "__YTKIOSK_WORKER__" }
}
'@

    # Random per-launch token the exit popup writes into the page title
    $ExitToken = 'ytkiosk-exit-' + [guid]::NewGuid().ToString('N')

    $injectSource = Join-Path $PSScriptRoot 'inject.js'
    if (-not (Test-Path -LiteralPath $injectSource)) { $injectSource = Join-Path $PSScriptRoot '..\shared\inject.js' }
    $injectJs = [System.IO.File]::ReadAllText($injectSource)
    $droppedFrameSetting = $DroppedFramePercent.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $injectJs = $injectJs.Replace('__YTKIOSK_EXIT_TOKEN__', $ExitToken).Replace('__YTKIOSK_DROPPED_FRAME_PERCENT__', $droppedFrameSetting).Replace('__YTKIOSK_MAX_QUALITY__', "$MaxQuality").Replace('__YTKIOSK_REBUFFER_LIMIT__', "$RebufferLimit").Replace('__YTKIOSK_SPONSORBLOCK_CATEGORIES__', $SponsorBlockCategories.ToLowerInvariant()).Replace('__YTKIOSK_FALLBACK_DAYS__', "$FallbackDays")
    Write-Utf8NoBom (Join-Path $ExtDir 'inject.js') $injectJs

    # SponsorBlock lookups run in the extension since the page policy blocks them in inject.js
    # client-hints.js and its rules make the client hints match the user agent below
    foreach ($file in 'sponsorblock-bridge.js', 'sponsorblock-background.js', 'client-hints.js', 'client-hints-rules.json') {
        Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $injectSource) $file) -Destination (Join-Path $ExtDir $file) -Force -ErrorAction Stop
    }

    # Brave keeps running a command line extension's first service worker even after a version bump
    # so the worker is named after its contents and every change loads as a new worker
    # The worker runs the SponsorBlock lookups and sets the client hint headers
    $workerJs = [System.IO.File]::ReadAllText((Join-Path $ExtDir 'sponsorblock-background.js')) + "`n" + [System.IO.File]::ReadAllText((Join-Path $ExtDir 'client-hints.js'))
    $workerHash = -join ([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($workerJs)) | ForEach-Object { $_.ToString('x2') })
    $worker = 'background-' + $workerHash.Substring(0, 12) + '.js'
    Get-ChildItem -LiteralPath $ExtDir -Filter 'background-*.js' | Remove-Item -Force
    Write-Utf8NoBom (Join-Path $ExtDir $worker) $workerJs
    $manifestPath = Join-Path $ExtDir 'manifest.json'
    Write-Utf8NoBom $manifestPath ([System.IO.File]::ReadAllText($manifestPath).Replace('__YTKIOSK_WORKER__', $worker))

    $extensions = $ExtDir
    if (Test-Path -LiteralPath (Join-Path $UBlockDir 'manifest.json')) {
        $extensions = "$ExtDir,$UBlockDir"
    } else {
        Write-Warning "uBlock Origin not found at $UBlockDir; launching without it."
    }

    # PS4 user agent makes YouTube serve its 4K TV interface
    # Keep it stable since switching TV identities can throttle the account
    # client-hints.js derives the client hints from it so they change along with it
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
    # Marks the last Brave exit as normal to suppress the restore pages prompt
    $prefsFile = Join-Path $ProfileDir 'Default\Preferences'
    if (Test-Path -LiteralPath $prefsFile) {
        $prefs = [System.IO.File]::ReadAllText($prefsFile)
        $fixed = $prefs -replace '"exit_type":\s*"[^"]*"', '"exit_type":"Normal"'
        if ($fixed -ne $prefs) { Write-Utf8NoBom $prefsFile $fixed }
    }

    # Deletes saved sessions so Brave opens only YouTube TV
    foreach ($session in 'Sessions', 'Current Session', 'Current Tabs', 'Last Session', 'Last Tabs') {
        Remove-Item -LiteralPath (Join-Path $ProfileDir "Default\$session") -Recurse -Force -ErrorAction SilentlyContinue
    }

    if (-not $BravePath) { $BravePath = Find-Brave }
    $brave = Start-Process -FilePath $BravePath -ArgumentList $braveArgs -PassThru

    # Brings the kiosk window to the front since Big Picture can keep focus
    # Attaches to the foreground app input queue because only that app may hand off focus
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

    # Closes Brave once the exit token shows in its window title
    # Force stops it if it is still running after 5 seconds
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
