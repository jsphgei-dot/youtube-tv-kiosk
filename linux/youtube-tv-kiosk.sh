#!/usr/bin/env bash
# Kiosk-mode YouTube TV interface, controller-navigable via AntiMicroX keyboard mapping.
# (Steam Input's own keyboard emulation doesn't work on this native Wayland session,
# it relies on XTest, which KWin restricts. AntiMicroX uses a real uinput device
# instead, which Wayland treats as genuine hardware input. Steam Input should be set
# to "Forced Off" for this shortcut so the raw controller passes through untouched.)

# The controller doesn't generate real keyboard/mouse events at the OS level (it's
# raw joystick input, or Steam Input's synthetic keys only fire on actual presses),
# so KDE's idle timer doesn't see "activity" while just watching video. Inhibit
# sleep/screensaver for as long as this app is running, same as any video player.
if [ -z "$YTKIOSK_INHIBITED" ]; then
  export YTKIOSK_INHIBITED=1
  exec systemd-inhibit --what=idle:sleep --who="YouTube Kiosk" --why="Media playback" "$0" "$@"
fi

PROFILE_DIR="$HOME/.var/app/com.brave.Browser/config/youtube-tv-profile"
mkdir -p "$PROFILE_DIR"

# In case a previous run got hard-killed before its exit trap could fire, clear
# out any lingering instance first so it doesn't keep grabbing the controller
# (and interfering with Switchfin / normal Big Picture navigation) after this
# session ends.
flatpak kill io.github.antimicrox.antimicrox 2>/dev/null
sleep 0.5

flatpak run io.github.antimicrox.antimicrox \
  --profile "$HOME/youtube-tv.gamecontroller.amgp" \
  --tray --hidden &
ANTIMICROX_PID=$!
trap 'kill "$ANTIMICROX_PID" 2>/dev/null; flatpak kill io.github.antimicrox.antimicrox 2>/dev/null' EXIT

# Steam kills this process on exit (not a graceful quit), which can leave a stale
# singleton lock behind and cause the browser to silently spin up a throwaway
# profile instead of reusing this one. Clear it defensively on every launch.
rm -f "$PROFILE_DIR/SingletonLock" "$PROFILE_DIR/SingletonSocket" "$PROFILE_DIR/SingletonCookie"

# This extension forces the player to the highest quality available per video
# (getAvailableQualityLevels() sometimes still under-reports vs what's really
# available, so this re-asserts on an interval) and skips sponsor/self-promo
# segments using SponsorBlock's community timestamp database, queried directly
# by video ID since there's no official SponsorBlock build for the
# youtube.com/tv surface this kiosk uses. It has to live under Brave's own
# flatpak data dir since the sandbox can't see arbitrary paths on the host.
#
# The screen/DPR spoof below turned out not to be the real fix for anything;
# the actual quality ceiling was tied to the spoofed user-agent below (see its
# comment). Left in place since it's harmless and may still affect the app's
# own "auto" quality heuristic before this extension's own force-quality call
# kicks in.
EXT_DIR="$HOME/.var/app/com.brave.Browser/data/force-4k-ext"
mkdir -p "$EXT_DIR"

# uBlock Origin, unpacked from its GitHub release (uBlock0_<ver>.chromium.zip).
# Brave Shields' own lists mostly target the regular youtube.com page and miss
# some ads on the youtube.com/tv surface. Its filter lists self-update; the
# extension itself only changes when this folder is replaced with a newer release.
UBO_DIR="$HOME/.var/app/com.brave.Browser/data/ublock-origin"

cat > "$EXT_DIR/manifest.json" <<'EOF'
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
    },
    {
      "matches": ["https://www.youtube.com/*"],
      "js": ["exit-bridge.js"],
      "run_at": "document_start"
    }
  ],
  "background": { "service_worker": "background.js" }
}
EOF

# Closes every Brave window once the exit popup puts this launch's token in the page title
cat > "$EXT_DIR/exit-bridge.js" <<'EOF'
var exitPoll = setInterval(function () {
  if (document.title !== "__YTKIOSK_EXIT_TOKEN__") return;
  clearInterval(exitPoll);
  chrome.runtime.sendMessage("ytkiosk-exit");
}, 250);
EOF

cat > "$EXT_DIR/background.js" <<'EOF'
chrome.runtime.onMessage.addListener(function (message) {
  if (message !== "ytkiosk-exit") return;
  chrome.windows.getAll(function (windows) {
    windows.forEach(function (w) { chrome.windows.remove(w.id); });
  });
});
EOF

cat > "$EXT_DIR/inject.js" <<'EOF'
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
EOF

# Random per-launch token the exit popup writes into the page title
EXIT_TOKEN="ytkiosk-exit-$(tr -d '-' < /proc/sys/kernel/random/uuid)"
sed -i "s/__YTKIOSK_EXIT_TOKEN__/$EXIT_TOKEN/g" "$EXT_DIR/inject.js" "$EXT_DIR/exit-bridge.js"

if [ -f "$UBO_DIR/manifest.json" ]; then
  LOAD_EXTS="$EXT_DIR,$UBO_DIR"
else
  echo "Warning: uBlock Origin not found at $UBO_DIR; launching without it." >&2
  LOAD_EXTS="$EXT_DIR"
fi

# Mark the last Brave exit as normal to suppress the restore pages prompt
PREFS_FILE="$PROFILE_DIR/Default/Preferences"
if [ -f "$PREFS_FILE" ]; then
  sed -i -E 's/"exit_type":[[:space:]]*"[^"]*"/"exit_type":"Normal"/g' "$PREFS_FILE"
fi

# Delete saved sessions so Brave opens only YouTube TV
for session in "Sessions" "Current Session" "Current Tabs" "Last Session" "Last Tabs"; do
  rm -rf "$PROFILE_DIR/Default/$session"
done

# youtube.com/tv only renders its TV UI (instead of redirecting to youtube.com)
# for a UA it recognizes as a real TV/console app, so some spoofed UA is required
# no matter what. This one used to claim an old Samsung Tizen smart TV, a real,
# well-documented device class that itself can't decode 60fps VP9 above 720p in
# hardware. YouTube evidently applies that same 720p cap to any client claiming
# that UA regardless of what this machine can actually decode, which is what was
# capping every 60fps video (very common for anything already at 4K nowadays)
# regardless of the screen/DPR spoof or forced quality calls. Swapped to a PS4
# Cobalt UA instead (same technique DeckTube uses for this exact use case: a
# controller-driven youtube.com/tv kiosk with SponsorBlock), a real device class
# with proper VP9 hardware decode, confirmed live to unlock full 4K60.
# GPU rasterization/zero-copy plus explicit VA-API hardware video decode, so
# the interface's animations stay smooth and playback actually uses this
# machine's AMD hardware decoder (confirmed present via vainfo) instead of
# falling back to software decode. --ignore-gpu-blocklist because Chromium
# sometimes still treats VA-API as experimental on Mesa/radeonsi.
flatpak run com.brave.Browser \
  --ozone-platform=x11 \
  --kiosk \
  --enable-gpu-rasterization \
  --enable-zero-copy \
  --ignore-gpu-blocklist \
  --enable-features=VaapiVideoDecoder,VaapiIgnoreDriverChecks \
  --load-extension="$LOAD_EXTS" \
  --disable-extensions-except="$LOAD_EXTS" \
  --user-data-dir="$PROFILE_DIR" \
  --user-agent="Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; youtube-tv-kiosk/1.0" \
  --autoplay-policy=no-user-gesture-required \
  --password-store=basic \
  --no-first-run \
  --disable-features=TranslateUI \
  "https://www.youtube.com/tv" &
BROWSER_PID=$!

# The compositor doesn't always hand keyboard focus to a newly-mapped kiosk window
# automatically (Big Picture can keep it), which silently breaks Steam Input's
# keyboard emulation even though the window renders fine on top. Force focus onto
# it once it appears, and keep reasserting in case focus gets stolen back.
(
  for i in $(seq 1 30); do
    WIN=$(wmctrl -l 2>/dev/null | grep -i "brave" | head -1 | awk '{print $1}')
    if [ -n "$WIN" ]; then
      wmctrl -i -a "$WIN"
      break
    fi
    sleep 0.5
  done
) &

wait "$BROWSER_PID"
