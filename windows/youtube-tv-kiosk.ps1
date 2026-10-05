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
    # uBlock Origin can't strip on the TV surface. Generated fresh on every
    # launch so it always matches this script. See the comments inside it.
    #
    # Note: it reports AV1 as unsupported, because the HTPC this was written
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

    $injectJs = @'
(function () {
  try {
    Object.defineProperty(window.screen, "width", { get: function () { return 3840; }, configurable: true });
    Object.defineProperty(window.screen, "height", { get: function () { return 2160; }, configurable: true });
    Object.defineProperty(window, "devicePixelRatio", { get: function () { return 4; }, configurable: true });
  } catch (e) {}

  // This machine's GPU (AMD Renoir/Vega) has no AV1 hardware decode (confirmed
  // via vainfo: VP9 profiles are listed, no AV1 profile at all), so an AV1
  // rendition at 4K/60fps would fall back to software decode and stutter.
  // Same fix DeckTube ships by default for the Steam Deck, which has the same
  // gap: make the codec-support checks the player actually uses report AV1 as
  // unsupported, so it falls back to VP9/H264 at the same resolution instead.
  function isAv1(type) {
    return typeof type === "string" && /av01/i.test(type);
  }
  try {
    var videoProto = HTMLMediaElement.prototype;
    var originalCanPlayType = videoProto.canPlayType;
    videoProto.canPlayType = function (type) {
      if (isAv1(type)) return "";
      return originalCanPlayType.call(this, type);
    };
    var originalIsTypeSupported = MediaSource.isTypeSupported;
    MediaSource.isTypeSupported = function (type) {
      if (isAv1(type)) return false;
      return originalIsTypeSupported.call(MediaSource, type);
    };
  } catch (e) {}
  try {
    var originalDecodingInfo = MediaCapabilities.prototype.decodingInfo;
    MediaCapabilities.prototype.decodingInfo = function (config) {
      if (isAv1(config && config.video && config.video.contentType)) {
        return Promise.resolve({ supported: false, smooth: false, powerEfficient: false });
      }
      return originalDecodingInfo.call(this, config);
    };
  } catch (e) {}

  // The TV interface's player element doesn't use id="movie_player" (that's
  // only on the regular youtube.com watch page); on youtube.com/tv it's
  // something like id="ytlr-player__player-container-player" instead, an
  // internal, version-specific id that could change on any YouTube update.
  // getElementById("movie_player") was therefore silently finding nothing
  // here the whole time, regardless of the screen/DPR spoof. Find the player
  // by what it can do instead of what it's called: any element exposing the
  // real player API (getAvailableQualityLevels/getVideoData) is the one we
  // want, which stays correct even if the id or markup shape changes.
  //
  // Also walk into shadow roots defensively: none exist on this page today,
  // but if a future YouTube build wraps the player in one, force every
  // attachShadow call to "open" (must happen before the page's own script
  // runs, hence document_start) so this search can still reach in.
  try {
    var ORIGINAL_ATTACH_SHADOW = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (init) {
      return ORIGINAL_ATTACH_SHADOW.call(this, Object.assign({}, init, { mode: "open" }));
    };
  } catch (e) {}

  var cachedPlayer = null;
  function isPlayerElement(el) {
    return typeof el.getAvailableQualityLevels === "function" && typeof el.getVideoData === "function";
  }
  function findMoviePlayer() {
    if (cachedPlayer && cachedPlayer.isConnected && isPlayerElement(cachedPlayer)) return cachedPlayer;
    var roots = [document];
    while (roots.length) {
      var root = roots.shift();
      var all = root.querySelectorAll ? root.querySelectorAll("*") : [];
      for (var i = 0; i < all.length; i++) {
        var el = all[i];
        if (isPlayerElement(el)) {
          cachedPlayer = el;
          return el;
        }
        if (el.shadowRoot) roots.push(el.shadowRoot);
      }
    }
    cachedPlayer = null;
    return null;
  }

  var QUALITY_ORDER = ["highres", "hd2160", "hd1440", "hd1080", "hd720", "large", "medium", "small", "tiny"];

  // Per-video quality caps tried in order when playback errors or stalls
  var QUALITY_FALLBACKS = ["hd1080", "hd720"];
  var STALL_MS = 10000;
  var qualityCapVideoId = null;
  var qualityCapStep = -1;
  var lastProgressTime = null;
  var lastProgressAt = 0;

  function qualityCap(player) {
    return videoIdOf(player) === qualityCapVideoId ? QUALITY_FALLBACKS[qualityCapStep] : undefined;
  }

  function forceHighestQuality(player) {
    if (typeof player.setPlaybackQuality !== "function") return;
    try {
      var available = typeof player.getAvailableQualityLevels === "function"
        ? player.getAvailableQualityLevels()
        : [];
      var cap = qualityCap(player);
      var allowed = cap ? QUALITY_ORDER.slice(QUALITY_ORDER.indexOf(cap)) : QUALITY_ORDER;
      var best = allowed.filter(function (q) { return available.indexOf(q) !== -1; })[0] || cap || "hd2160";
      if (typeof player.setPlaybackQualityRange === "function") {
        player.setPlaybackQualityRange(best, best);
      }
      player.setPlaybackQuality(best);
    } catch (e) {}
  }

  // Lowers this video's quality cap one step and reloads it at the same position
  function stepDownQuality(player, reason) {
    var videoId = videoIdOf(player);
    if (!videoId || adActive) return;
    if (videoId !== qualityCapVideoId) {
      qualityCapVideoId = videoId;
      qualityCapStep = -1;
    }
    if (qualityCapStep >= QUALITY_FALLBACKS.length - 1) return;
    qualityCapStep++;
    var quality = QUALITY_FALLBACKS[qualityCapStep];
    var resumeAt = playerTime(player) || 0;
    adLog({ type: "quality-fallback", videoId: videoId, quality: quality, reason: reason, position: resumeAt });
    forceHighestQuality(player);
    try {
      if (typeof player.loadVideoById === "function") player.loadVideoById(videoId, resumeAt, quality);
    } catch (e) {}
  }

  // Steps quality down when a playing video makes no progress for STALL_MS
  function checkStall(player, video) {
    if (adActive || video.paused || video.ended || video.currentTime !== lastProgressTime) {
      lastProgressTime = video.currentTime;
      lastProgressAt = Date.now();
    } else if (Date.now() - lastProgressAt >= STALL_MS) {
      lastProgressAt = Date.now();
      stepDownQuality(player, "stall");
    }
  }

  function videoOf(player) {
    return (player.querySelector && player.querySelector("video")) || document.querySelector("video");
  }

  // Logs the codec and resolution the player picked once per video
  var codecLoggedFor = null;
  function logPlaybackCodec(player) {
    var videoId = videoIdOf(player);
    if (!videoId || videoId === codecLoggedFor) return;
    var stats = {};
    try { stats = player.getStatsForNerds() || {}; } catch (e) {}
    if (!stats.codecs) return;
    codecLoggedFor = videoId;
    adLog({ type: "codec", videoId: videoId, codecs: stats.codecs, resolution: stats.resolution });
  }

  // SponsorBlock: fetch skip segments for the current video from the public API
  // and jump past them once playback reaches them. This queries by raw video ID
  // (no privacy-preserving hash-prefix lookup), which is fine for a personal
  // kiosk but worth knowing if this script is ever shared or reused elsewhere.
  var SPONSORBLOCK_CATEGORIES = ["sponsor"];
  var sponsorSegments = [];
  var sponsorVideoId = null;

  function fetchSponsorSegments(videoId) {
    var url = "https://sponsor.ajay.app/api/skipSegments?videoID=" + encodeURIComponent(videoId) +
      "&categories=" + encodeURIComponent(JSON.stringify(SPONSORBLOCK_CATEGORIES));
    fetch(url)
      .then(function (res) { return res.ok ? res.json() : []; })
      .then(function (data) {
        sponsorSegments = (data || []).map(function (entry) { return entry.segment; });
      })
      .catch(function () { sponsorSegments = []; });
  }

  function skipSponsorSegments(player) {
    var data;
    try {
      data = player.getVideoData();
    } catch (e) {
      return;
    }
    var videoId = data && data.video_id;
    if (!videoId) return;

    if (videoId !== sponsorVideoId) {
      sponsorVideoId = videoId;
      sponsorSegments = [];
      fetchSponsorSegments(videoId);
      return;
    }

    if (!sponsorSegments.length || typeof player.getCurrentTime !== "function") return;
    var t = player.getCurrentTime();
    for (var i = 0; i < sponsorSegments.length; i++) {
      var seg = sponsorSegments[i];
      if (t >= seg[0] && t < seg[1] - 0.25) {
        player.seekTo(seg[1], true);
        break;
      }
    }
  }

  // Ads stitched straight into the video stream ("SSAP", server side ad
  // insertion) can't be stripped from the player response the way uBlock
  // Origin handles regular ads, and uBO's own countermeasure for them
  // explicitly bails out on youtube.com/tv. So handle them here: detect an ad
  // by any of a few independent signals, then click Skip if it's offered,
  // seek past it the way uBO's script does on the regular site, and failing
  // both, fast forward through it muted. None of these signals are documented
  // APIs, so every detection is logged to this page's localStorage under
  // "ytkiosk-adlog" (readable from the profile on disk) to see which ones
  // actually fire on this surface. Deliberately no remote debugging port for
  // that: it risks getting this kiosk refused by the streaming side.
  var AD_LOG_KEY = "ytkiosk-adlog";
  var AD_TEXT = /^(skip( ads?)?|ad(\s*[\u00b7:.]?\s*\d+(\s*of\s*\d+)?)?|sponsored)$/i;
  var SKIP_TEXT = /^skip( ads?)?$/i;
  var adActive = false;
  var adStartedAt = 0;
  var adActions = [];
  var lastAdSeekAt = 0;
  var savedRate = null;
  var savedMuted = null;
  var probedPlayer = false;
  var AD_END_GRACE_TICKS = 2;
  var AD_TICK_MS = 1000;
  var CONTENT_SAMPLES_MAX = 12;
  var adQuietTicks = 0;
  var contentSamples = [];
  var resumePoint = null;

  function adLog(entry) {
    try {
      entry.at = new Date().toISOString();
      var log = JSON.parse(localStorage.getItem(AD_LOG_KEY) || "[]");
      log.push(entry);
      localStorage.setItem(AD_LOG_KEY, JSON.stringify(log.slice(-40)));
    } catch (e) {}
  }

  function playerDebugInfo(player) {
    try {
      var stats = player.getStatsForNerds && player.getStatsForNerds();
      return (stats && stats.debug_info) || "";
    } catch (e) {
      return "";
    }
  }

  // Once per page load, record which player APIs exist on this surface, so
  // the log shows whether the SSAP check can work here at all even before
  // any ad has played.
  function probePlayer(player) {
    if (probedPlayer) return;
    probedPlayer = true;
    adLog({
      type: "probe",
      hasStats: typeof player.getStatsForNerds,
      hasProgress: typeof player.getProgressState,
      hasSeek: typeof player.seekTo,
      debugInfo: String(playerDebugInfo(player)).slice(0, 80)
    });
  }

  function isSsapAd(player) {
    return /^SSAP,\s*AD/i.test(String(playerDebugInfo(player)));
  }

  function playerTime(player) {
    try { return player.getCurrentTime(); } catch (e) { return null; }
  }

  function videoIdOf(player) {
    try { return (player.getVideoData() || {}).video_id; } catch (e) { return undefined; }
  }

  function sampleContent(player) {
    contentSamples.push({ time: playerTime(player), videoId: videoIdOf(player), at: Date.now() });
    if (contentSamples.length > CONTENT_SAMPLES_MAX) contentSamples.shift();
  }

  // Last content position sampled before the cutoff time
  function sampleBefore(cutoff) {
    for (var i = contentSamples.length - 1; i >= 0; i--) {
      if (contentSamples[i].at <= cutoff) return contentSamples[i];
    }
    return null;
  }

  // Samples the content position and catches stream ads on every timeupdate
  // Also re-mutes the video during ads and logs playback errors
  function watchVideo(video) {
    if (video.ytkioskWatched) return;
    video.ytkioskWatched = true;
    video.addEventListener("error", function () {
      var error = video.error || {};
      var player = findMoviePlayer();
      adLog({ type: "video-error", code: error.code, message: error.message, videoId: player && videoIdOf(player) });
      if (player) stepDownQuality(player, "error " + error.code);
    });
    video.addEventListener("volumechange", function () {
      if (adActive && !video.muted) video.muted = true;
    });
    video.addEventListener("timeupdate", function () {
      if (adActive) return;
      var player = findMoviePlayer();
      if (!player) return;
      if (isSsapAd(player)) handleAds(player, 0);
      else sampleContent(player);
    });
  }

  // Restores playback and rewinds any overskip to where the content left off or the start
  function endAd(player, video) {
    var videoId = videoIdOf(player);
    adActive = false;
    adQuietTicks = 0;
    video.playbackRate = savedRate;
    video.muted = savedMuted;
    savedRate = savedMuted = null;
    var resumeAt = resumePoint && resumePoint.videoId === videoId ? resumePoint.time : 0;
    var endTime = playerTime(player);
    try {
      if (adActions.length && endTime > resumeAt + 1) {
        player.seekTo(resumeAt, true);
        adActions.push("rewind");
      }
    } catch (e) {}
    adLog({
      type: "ad-end",
      secs: Math.round((Date.now() - adStartedAt) / 1000),
      actions: adActions,
      playerTime: endTime,
      videoTime: video.currentTime,
      resumeAt: resumeAt
    });
  }

  // lagMs is how long the ad may have played before this call noticed it
  function handleAds(player, lagMs) {
    var video = videoOf(player);
    if (!video) return;
    probePlayer(player);
    watchVideo(video);

    var signals = [];
    if (isSsapAd(player)) signals.push("ssap");
    // Text checks only while something is actually playing, so a "Sponsored"
    // tile on the home screen can't trip this.
    var skipButton = null;
    if (!video.paused) {
      var adTexts = findLeavesByText(AD_TEXT);
      if (adTexts.length) signals.push("text:" + adTexts[0].textContent.trim().slice(0, 20));
      for (var i = 0; i < adTexts.length; i++) {
        if (SKIP_TEXT.test(adTexts[i].textContent.trim())) {
          skipButton = adTexts[i];
          break;
        }
      }
    }

    if (!signals.length) {
      if (!adActive) return;
      // Stay muted through the short gap between back to back ads
      video.playbackRate = savedRate;
      if (++adQuietTicks >= AD_END_GRACE_TICKS) endAd(player, video);
      return;
    }

    adQuietTicks = 0;
    if (!adActive) {
      adActive = true;
      adStartedAt = Date.now();
      adActions = [];
      savedRate = video.playbackRate;
      savedMuted = video.muted;
      resumePoint = sampleBefore(Date.now() - lagMs);
      adLog({
        type: "ad-start",
        signals: signals,
        debugInfo: String(playerDebugInfo(player)).slice(0, 80),
        videoId: videoIdOf(player),
        playerTime: playerTime(player),
        videoTime: video.currentTime,
        resumeAt: resumePoint && resumePoint.time
      });
    }
    video.muted = true;

    if (skipButton) {
      var clickable = skipButton;
      for (var j = 0; j < 5 && clickable && !/button/i.test(clickable.tagName); j++) clickable = clickable.parentElement;
      (clickable || skipButton).click();
      adActions.push("skip-click");
      return;
    }

    if (signals.indexOf("ssap") !== -1 && Date.now() - lastAdSeekAt > 3000) {
      try {
        var progress = player.getProgressState && player.getProgressState();
        if (progress && progress.duration > 0) {
          player.seekTo(progress.duration, true);
          lastAdSeekAt = Date.now();
          adActions.push("seek");
          return;
        }
      } catch (e) {}
    }

    if (adActions.indexOf("fast-forward") === -1) adActions.push("fast-forward");
    video.playbackRate = 16;
  }

  // Best-effort text-based element finder, used below for the Shorts shelf
  // and "are you still watching" dismissal: this TV interface's CSS classes
  // are minified/hashed per build (e.g. "drtGKc rwARHc uoh6N"), not stable
  // names, so matching by visible text is more durable than guessing a
  // selector that'll break on the next YouTube deploy.
  function findLeavesByText(pattern) {
    var all = document.querySelectorAll("*");
    var matches = [];
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      if (el.children.length === 0 && el.textContent && pattern.test(el.textContent.trim())) {
        matches.push(el);
      }
    }
    return matches;
  }
  function findLeafByText(pattern) {
    return findLeavesByText(pattern)[0] || null;
  }

  // Hides the Shorts shelf on the TV home feed: the sidebar nav also has a
  // "Shorts" label, so this checks every match for a shelf-shaped ancestor
  // (not just the first) rather than stopping at the nav entry.
  function hideShortsShelf() {
    var headings = findLeavesByText(/^shorts$/i);
    for (var h = 0; h < headings.length; h++) {
      var el = headings[h];
      for (var i = 0; i < 8 && el; i++) {
        if (el.tagName && /shelf/i.test(el.tagName)) {
          el.style.display = "none";
          break;
        }
        el = el.parentElement;
      }
    }
  }

  // Auto-dismiss the periodic "Are you still watching?" prompt instead of
  // leaving it sitting there waiting for a remote press. Best-effort: click
  // whatever's pre-focused inside the dialog, TV UIs default focus to the
  // safe/continue option, falling back to the first button-like element.
  var dismissedStillWatching = false;
  function findButtonLike(root) {
    var all = root.querySelectorAll ? root.querySelectorAll("*") : [];
    for (var i = 0; i < all.length; i++) {
      if (/button/i.test(all[i].tagName)) return all[i];
    }
    return null;
  }
  function dismissStillWatchingPrompt() {
    var heading = findLeafByText(/are you still watching/i);
    if (!heading) {
      dismissedStillWatching = false;
      return;
    }
    if (dismissedStillWatching) return;
    var container = heading;
    for (var i = 0; i < 10 && container; i++) {
      var button = (container.querySelector && container.querySelector("[focused]")) || findButtonLike(container);
      if (button) {
        button.click();
        dismissedStillWatching = true;
        return;
      }
      container = container.parentElement;
    }
  }

  // Hide the mouse cursor after a few seconds of no movement (a controller
  // has no cursor of its own, so it's only ever visible from a stray touch
  // of the physical mouse) and show it again the instant it moves. Same
  // technique the DeckTube kiosk project uses for this exact purpose: no
  // OS-level dependency, just toggling the cursor CSS property.
  var CURSOR_IDLE_MS = 3000;
  var cursorHidden = false;
  var lastMouseActivity = Date.now();

  function showCursor() {
    document.documentElement.style.cursor = "default";
    cursorHidden = false;
  }
  function hideCursor() {
    document.documentElement.style.cursor = "none";
    cursorHidden = true;
  }
  window.addEventListener("mousemove", function () {
    lastMouseActivity = Date.now();
    if (cursorHidden) showCursor();
  });
  window.addEventListener("mousedown", function () {
    lastMouseActivity = Date.now();
    if (cursorHidden) showCursor();
  });
  setInterval(function () {
    if (!cursorHidden && Date.now() - lastMouseActivity >= CURSOR_IDLE_MS) hideCursor();
  }, 200);

  // youtube.com/tv is a single-page app, videos change without a full
  // navigation, so keep re-asserting rather than running this once.
  setInterval(function () {
    hideShortsShelf();
    dismissStillWatchingPrompt();
    var player = findMoviePlayer();
    if (!player) return;
    forceHighestQuality(player);
    logPlaybackCodec(player);
    skipSponsorSegments(player);
    var video = videoOf(player);
    if (video) checkStall(player, video);
  }, 1500);

  // Ads get their own faster loop so they're caught within a second.
  setInterval(function () {
    var player = findMoviePlayer();
    if (player) handleAds(player, AD_TICK_MS);
  }, AD_TICK_MS);

  // Exit combo: hold L3 + R3 (both sticks pressed in) on the controller for a second,
  // or hold Escape + Enter together (A + B when they send Enter and Escape),
  // then confirm in the popup. A page can't close the browser window itself,
  // so choosing Exit puts this launch's one-time token in the page title, and
  // whatever watches for that title (launcher or extension) closes Brave.
  // Top frame only, since this script also runs in every iframe.
  if (window.top !== window) return;

  var EXIT_TOKEN = "__YTKIOSK_EXIT_TOKEN__";
  var EXIT_HOLD_MS = 1000;
  // Pads without the standard mapping report raw button order with L3 and R3 at 9 and 10
  var PAD_BUTTONS = {
    standard: { a: 0, b: 1, l3: 10, r3: 11, up: 12, down: 13, left: 14, right: 15 },
    raw: { a: 0, b: 1, l3: 9, r3: 10 }
  };
  var exitDialog = null;
  var exitButtons = [];
  var exitChoice = 0; // 0 = Cancel, 1 = Exit
  var exiting = false;
  var padsBlocked = false;
  var swallowKeyUp = null;

  // While the popup is open (and until every button driving it is released),
  // hide the controller from the page so YouTube doesn't act on the same
  // presses. Must be in place before the page's own script runs.
  var originalGetGamepads = null;
  try {
    if (navigator.getGamepads) {
      originalGetGamepads = navigator.getGamepads.bind(navigator);
      Navigator.prototype.getGamepads = function () {
        return padsBlocked ? [] : originalGetGamepads();
      };
    }
  } catch (e) {}

  function renderExitChoice() {
    for (var i = 0; i < exitButtons.length; i++) {
      var on = i === exitChoice;
      exitButtons[i].style.background = on ? "#f1f1f1" : "rgba(255,255,255,0.12)";
      exitButtons[i].style.color = on ? "#0f0f0f" : "#f1f1f1";
      exitButtons[i].style.transform = on ? "scale(1.06)" : "none";
    }
  }

  function openExitDialog() {
    if (exitDialog || exiting) return;
    exitDialog = document.createElement("div");
    exitDialog.style.cssText = "position:fixed;inset:0;z-index:2147483647;display:flex;" +
      "align-items:center;justify-content:center;background:rgba(0,0,0,0.78);" +
      "font-family:Roboto,'YouTube Sans',Arial,sans-serif;";
    var box = document.createElement("div");
    box.style.cssText = "background:#212121;color:#f1f1f1;padding:56px 72px;border-radius:24px;" +
      "text-align:center;box-shadow:0 16px 48px rgba(0,0,0,0.6);";
    var title = document.createElement("div");
    title.textContent = "Exit YouTube?";
    title.style.cssText = "font-size:44px;font-weight:500;margin-bottom:16px;";
    var hint = document.createElement("div");
    hint.textContent = "A to choose, B to go back";
    hint.style.cssText = "font-size:24px;color:#aaa;margin-bottom:44px;";
    var row = document.createElement("div");
    row.style.cssText = "display:flex;gap:32px;justify-content:center;";
    exitButtons = ["Cancel", "Exit"].map(function (label, i) {
      var b = document.createElement("div");
      b.textContent = label;
      b.style.cssText = "font-size:32px;font-weight:500;padding:18px 56px;border-radius:999px;" +
        "cursor:pointer;transition:transform 120ms,background 120ms;";
      b.addEventListener("click", function () { exitChoice = i; confirmExitChoice(); });
      row.appendChild(b);
      return b;
    });
    box.appendChild(title);
    box.appendChild(hint);
    box.appendChild(row);
    exitDialog.appendChild(box);
    exitChoice = 0; // default to the safe option
    renderExitChoice();
    padsBlocked = true;
    document.documentElement.appendChild(exitDialog);
  }

  function closeExitDialog() {
    if (exitDialog) exitDialog.remove();
    exitDialog = null;
  }

  function confirmExitChoice() {
    if (exitChoice !== 1) {
      closeExitDialog();
      return;
    }
    exiting = true;
    // textContent, not innerHTML: YouTube enforces Trusted Types, which
    // makes any innerHTML assignment throw.
    exitDialog.firstChild.textContent = "Closing YouTube";
    exitDialog.firstChild.style.fontSize = "40px";
    setInterval(function () {
      if (document.title !== EXIT_TOKEN) document.title = EXIT_TOKEN;
    }, 200);
    document.title = EXIT_TOKEN;
  }

  var keysDown = {};
  window.addEventListener("blur", function () { keysDown = {}; });
  function onExitKey(e) {
    if (e.type === "keydown") keysDown[e.key] = true;
    if (e.type === "keyup") keysDown[e.key] = false;

    if (!exitDialog) {
      if (e.type === "keyup" && swallowKeyUp === e.key) {
        swallowKeyUp = null;
        e.preventDefault();
        e.stopImmediatePropagation();
      } else if (e.type === "keydown" && keysDown.Escape && keysDown.Enter) {
        e.preventDefault();
        e.stopImmediatePropagation();
        openExitDialog();
      }
      return;
    }
    // Popup open: nothing reaches YouTube.
    e.preventDefault();
    e.stopImmediatePropagation();
    if (e.type !== "keydown" || e.repeat || exiting) return;
    if (e.key === "ArrowLeft" || e.key === "ArrowUp") {
      exitChoice = 0;
      renderExitChoice();
    } else if (e.key === "ArrowRight" || e.key === "ArrowDown") {
      exitChoice = 1;
      renderExitChoice();
    } else if (e.key === "Enter" || e.key === " ") {
      swallowKeyUp = e.key;
      confirmExitChoice();
    } else if (e.key === "Escape" || e.key === "Backspace" || e.key === "GoBack" || e.key === "BrowserBack") {
      swallowKeyUp = e.key;
      closeExitDialog();
    }
  }
  ["keydown", "keyup", "keypress"].forEach(function (type) {
    window.addEventListener(type, onExitKey, true);
  });

  var comboSince = 0;
  var prevPressed = {};
  setInterval(function () {
    if (!originalGetGamepads) return;
    var pads;
    try { pads = originalGetGamepads(); } catch (e) { return; }
    var pressed = {};
    var any = false;
    for (var p = 0; p < pads.length; p++) {
      var pad = pads[p];
      if (!pad) continue;
      var map = pad.mapping === "standard" ? PAD_BUTTONS.standard : PAD_BUTTONS.raw;
      for (var name in map) {
        var b = pad.buttons[map[name]];
        if (b && b.pressed) { pressed[name] = true; any = true; }
      }
    }
    function edge(i) { return pressed[i] && !prevPressed[i]; }

    if (exitDialog && !exiting) {
      if (edge("left") || edge("up")) { exitChoice = 0; renderExitChoice(); }
      if (edge("right") || edge("down")) { exitChoice = 1; renderExitChoice(); }
      if (edge("a")) confirmExitChoice();
      else if (edge("b")) closeExitDialog();
    } else if (!exitDialog) {
      if (padsBlocked && !any) padsBlocked = false;
      if (pressed.l3 && pressed.r3) {
        if (!comboSince) comboSince = Date.now();
        else if (Date.now() - comboSince >= EXIT_HOLD_MS) {
          comboSince = 0;
          openExitDialog();
        }
      } else {
        comboSince = 0;
      }
    }
    prevPressed = pressed;
  }, 50);
})();
'@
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
