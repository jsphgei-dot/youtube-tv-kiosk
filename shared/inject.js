(function () {
  try {
    Object.defineProperty(window.screen, "width", { get: function () { return 3840; }, configurable: true });
    Object.defineProperty(window.screen, "height", { get: function () { return 2160; }, configurable: true });
    Object.defineProperty(window, "devicePixelRatio", { get: function () { return 4; }, configurable: true });
  } catch (e) {}

  // Finds the player by its API since its element id changes between YouTube builds
  // Shadow roots are forced open so the search can reach inside them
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

  // Highest quality to request taken from the launcher max quality setting and unset means the best available
  var QUALITY_BY_HEIGHT = { 2160: "hd2160", 1440: "hd1440", 1080: "hd1080", 720: "hd720", 480: "large", 360: "medium" };
  var MAX_QUALITY = QUALITY_BY_HEIGHT["__YTKIOSK_MAX_QUALITY__"] || null;

  // Per-video quality caps tried in order below MAX_QUALITY when playback errors stalls or rebuffers
  // Each video's working cap is saved so rewatches start at that quality
  var QUALITY_FALLBACKS = ["hd1080", "hd720", "large", "medium"].filter(function (q) {
    return !MAX_QUALITY || QUALITY_ORDER.indexOf(q) > QUALITY_ORDER.indexOf(MAX_QUALITY);
  }).slice(0, 2);
  // Lowest quality the player may switch down to by itself
  // A range with the same top and bottom locks the player and stops it from recovering on its own
  var QUALITY_FLOOR = QUALITY_FALLBACKS[QUALITY_FALLBACKS.length - 1] || null;
  // Failures within this long after a reload belong to the old load and are ignored
  var RELOAD_GRACE_MS = 5000;
  var lastReloadAt = -Infinity;
  // Videos already reloaded once at the same quality this session
  var retriedVideos = {};
  var playerErrorShown = false;
  // Rebuffers within REBUFFER_WINDOW_MS that trigger a fallback from the launcher setting and 0 turns the check off
  var REBUFFER_SETTING = "__YTKIOSK_REBUFFER_LIMIT__";
  var REBUFFER_LIMIT = /^\d+$/.test(REBUFFER_SETTING) ? Number(REBUFFER_SETTING) : 3;
  var REBUFFER_WINDOW_MS = 60000;
  var REBUFFER_GRACE_MS = 3000;
  var rebuffers = [];
  var lastJumpAt = 0;
  var QUALITY_CAPS_KEY = "ytkiosk-quality-caps";
  var QUALITY_CAPS_MAX = 200;
  // Days a saved fallback lasts from the launcher setting and 0 keeps it for good
  // Defaults to a day since startup failures on a video usually clear up on YouTube's side
  var FALLBACK_DAYS_SETTING = "__YTKIOSK_FALLBACK_DAYS__";
  var FALLBACK_DAYS = /^\d+$/.test(FALLBACK_DAYS_SETTING) ? Number(FALLBACK_DAYS_SETTING) : 1;
  var DAY_MS = 86400000;
  var STALL_MS = 10000;
  // Percent of frames dropped over DROPPED_FRAME_WINDOW_MS that triggers a fallback
  // Launchers fill this in from their dropped frame setting and 0 turns the check off
  var DROPPED_FRAME_SETTING = "__YTKIOSK_DROPPED_FRAME_PERCENT__";
  var DROPPED_FRAME_PERCENT = /^\d+(\.\d+)?$/.test(DROPPED_FRAME_SETTING) ? Number(DROPPED_FRAME_SETTING) : 20;
  var DROPPED_FRAME_WINDOW_MS = 10000;
  var DROPPED_FRAME_MIN_FRAMES = 60;
  var frameWindow = null;
  var qualityCaps = loadQualityCaps();
  var lastProgressTime = null;
  var lastProgressAt = 0;

  // Older saves hold only the step so they count as saved now
  function loadQualityCaps() {
    var caps;
    try { caps = JSON.parse(localStorage.getItem(QUALITY_CAPS_KEY) || "{}"); } catch (e) { return {}; }
    var converted = false;
    for (var id in caps) {
      if (typeof caps[id] === "number") { caps[id] = { step: caps[id], at: Date.now() }; converted = true; }
    }
    if (converted) try { localStorage.setItem(QUALITY_CAPS_KEY, JSON.stringify(caps)); } catch (e) {}
    return caps;
  }

  // Saved fallback step for a video or undefined when there is none or it expired
  function savedStep(videoId) {
    var cap = qualityCaps[videoId];
    if (!cap) return undefined;
    if (FALLBACK_DAYS && Date.now() - cap.at > FALLBACK_DAYS * DAY_MS) {
      delete qualityCaps[videoId];
      return undefined;
    }
    return cap.step;
  }

  // Saves the cap as the newest entry and drops the oldest past QUALITY_CAPS_MAX
  function saveQualityCap(videoId, step) {
    delete qualityCaps[videoId];
    qualityCaps[videoId] = { step: step, at: Date.now() };
    var ids = Object.keys(qualityCaps);
    for (var i = 0; i < ids.length - QUALITY_CAPS_MAX; i++) delete qualityCaps[ids[i]];
    try { localStorage.setItem(QUALITY_CAPS_KEY, JSON.stringify(qualityCaps)); } catch (e) {}
  }

  function qualityCap(player) {
    return QUALITY_FALLBACKS[savedStep(videoIdOf(player))];
  }

  function forceHighestQuality(player) {
    if (typeof player.setPlaybackQuality !== "function") return;
    try {
      var available = typeof player.getAvailableQualityLevels === "function"
        ? player.getAvailableQualityLevels()
        : [];
      var cap = qualityCap(player) || MAX_QUALITY;
      var allowed = cap ? QUALITY_ORDER.slice(QUALITY_ORDER.indexOf(cap)) : QUALITY_ORDER;
      var best = allowed.filter(function (q) { return available.indexOf(q) !== -1; })[0] || cap || "hd2160";
      var floor = QUALITY_FLOOR && QUALITY_ORDER.indexOf(QUALITY_FLOOR) > QUALITY_ORDER.indexOf(best) ? QUALITY_FLOOR : best;
      // setPlaybackQualityRange takes the lowest quality first
      // setPlaybackQuality is only a fallback since it sets both ends and locks the range again
      if (typeof player.setPlaybackQualityRange === "function") player.setPlaybackQualityRange(floor, best);
      else player.setPlaybackQuality(best);
    } catch (e) {}
  }

  function reloadedRecently() {
    return Date.now() - lastReloadAt < RELOAD_GRACE_MS;
  }

  // Reloads the video at the same position or the live edge and returns where it resumed
  function reloadVideo(player, videoId, quality) {
    var live = isLive(player, videoOf(player));
    var resumeAt = live ? undefined : playerTime(player) || 0;
    lastReloadAt = Date.now();
    try {
      if (typeof player.loadVideoById === "function") player.loadVideoById(videoId, resumeAt, quality);
    } catch (e) {}
    return { position: resumeAt, live: live };
  }

  // Lowers this video's quality cap one step and reloads it
  function stepDownQuality(player, reason) {
    var videoId = videoIdOf(player);
    if (!videoId || adActive || reloadedRecently()) return;
    var saved = savedStep(videoId);
    var step = saved === undefined ? 0 : saved + 1;
    if (step >= QUALITY_FALLBACKS.length) return;
    recentFallbacks[videoId] = { previous: qualityCaps[videoId] || null, at: Date.now() };
    saveQualityCap(videoId, step);
    var quality = QUALITY_FALLBACKS[step];
    forceHighestQuality(player);
    var at = reloadVideo(player, videoId, quality);
    adLog({ type: "quality-fallback", videoId: videoId, quality: quality, reason: reason, position: at.position, live: at.live });
  }

  // Reloads a failed video once at the same quality since failures at startup are often temporary
  // and only steps quality down when it fails again
  function recoverPlayback(player, reason) {
    var videoId = videoIdOf(player);
    if (!videoId || adActive || reloadedRecently()) return;
    if (retriedVideos[videoId]) return stepDownQuality(player, reason);
    retriedVideos[videoId] = true;
    var at = reloadVideo(player, videoId);
    adLog({ type: "retry", videoId: videoId, reason: reason, position: at.position, live: at.live });
  }

  // YouTube's attestation rejection (ump.spsrejectfailure) stops a video about a minute in
  // The server rejects the playback session itself so a lower quality cannot help
  // As Morphe moves a rejected video to a fresh session the page is reloaded and the video resumes where it stopped
  // Each video gets one session reload per launch so a lasting rejection cannot loop
  // When the streams carried pcm2=yes the visitor id is in YouTube's attestation A/B test
  // and as Morphe does it is replaced once per launch before the reload, which keeps the sign in
  var ATTESTATION_ERROR = /spsreject|attestation/i;
  var RESUME_KEY = "ytkiosk-resume";
  var LAUNCH_STATE_KEY = "ytkiosk-launch-state";
  var VISITOR_STORAGE_KEY = "sandboxed-visitor-id";
  var VISITOR_RESET_TIMEOUT_MS = 3000;
  var RESUME_TIMEOUT_MS = 60000;
  var RESUME_SLACK_SECONDS = 5;
  // Fallbacks a stall saved shortly before the rejection are undone since the stall was the rejection
  var FALLBACK_UNDO_MS = 120000;
  var recentFallbacks = {};
  var pcm2ByVideo = {};
  var pendingResume = takePendingResume();
  var resumeLoadedAt = Date.now();

  function launchToken() {
    return typeof EXIT_TOKEN === "string" ? EXIT_TOKEN : "";
  }

  // Per launch record of the session reloads and the visitor reset kept across reloads of the tab
  function loadLaunchState() {
    var state = null;
    try { state = JSON.parse(sessionStorage.getItem(LAUNCH_STATE_KEY) || "null"); } catch (e) {}
    if (!state || state.token !== launchToken()) state = { token: launchToken(), reloads: {}, visitorReset: false };
    return state;
  }

  function saveLaunchState(state) {
    try { sessionStorage.setItem(LAUNCH_STATE_KEY, JSON.stringify(state)); } catch (e) {}
  }

  function takePendingResume() {
    if (window.top !== window) return null;
    var resume = null;
    try {
      resume = JSON.parse(sessionStorage.getItem(RESUME_KEY) || "null");
      sessionStorage.removeItem(RESUME_KEY);
    } catch (e) {}
    return resume;
  }

  function undoRecentFallback(videoId) {
    var recent = recentFallbacks[videoId];
    delete recentFallbacks[videoId];
    if (!recent || Date.now() - recent.at > FALLBACK_UNDO_MS) return false;
    if (recent.previous) qualityCaps[videoId] = recent.previous;
    else delete qualityCaps[videoId];
    try { localStorage.setItem(QUALITY_CAPS_KEY, JSON.stringify(qualityCaps)); } catch (e) {}
    return true;
  }

  function recoverSession(player, reason) {
    if (window.top !== window) return;
    var videoId = videoIdOf(player);
    if (!videoId) return;
    var undone = undoRecentFallback(videoId);
    var state = loadLaunchState();
    if (state.reloads[videoId] || adActive) {
      adLog({ type: "session-reload-skipped", videoId: videoId, reason: reason, fallbackUndone: undone, why: adActive ? "ad" : "already reloaded" });
      return;
    }
    state.reloads[videoId] = true;
    var live = isLive(player, videoOf(player));
    var position = live ? null : playerTime(player) || 0;
    var resetVisitor = pcm2ByVideo[videoId] === "yes" && !state.visitorReset;
    if (resetVisitor) state.visitorReset = true;
    saveLaunchState(state);
    try { sessionStorage.setItem(RESUME_KEY, JSON.stringify({ videoId: videoId, position: position, live: live })); } catch (e) {}
    adLog({ type: "session-reload", videoId: videoId, reason: reason, position: position, live: live, visitorReset: resetVisitor, fallbackUndone: undone });
    if (resetVisitor) resetVisitorThenReload(videoId);
    else reloadPage(videoId);
  }

  // Reloads the page on the watch screen of the video
  function reloadPage(videoId) {
    try { location.hash = "#/watch?v=" + encodeURIComponent(videoId); } catch (e) {}
    location.reload();
  }

  // The page drops its stored visitor id and the extension worker removes the visitor cookies
  // which page scripts cannot touch, then the page reloads with a new visitor id either way
  function resetVisitorThenReload(videoId) {
    try { localStorage.removeItem(VISITOR_STORAGE_KEY); } catch (e) {}
    var done = false;
    function finish(removed) {
      if (done) return;
      done = true;
      adLog({ type: "visitor-reset", videoId: videoId, cookiesRemoved: removed });
      reloadPage(videoId);
    }
    window.addEventListener("message", function (event) {
      var data = event.data;
      if (event.source !== window || !data || data.ytkiosk !== "visitor-reset-response") return;
      finish(data.removed || []);
    });
    window.postMessage({ ytkiosk: "visitor-reset-request" }, "*");
    setTimeout(function () { finish(null); }, VISITOR_RESET_TIMEOUT_MS);
  }

  // Seeks back to where the video stopped once the reloaded page plays it
  function resumeAfterSessionReload(player) {
    if (!pendingResume) return;
    if (Date.now() - resumeLoadedAt > RESUME_TIMEOUT_MS) {
      adLog({ type: "session-resume", videoId: pendingResume.videoId, resumed: false });
      pendingResume = null;
      return;
    }
    if (videoIdOf(player) !== pendingResume.videoId) return;
    var resume = pendingResume;
    pendingResume = null;
    var now = playerTime(player) || 0;
    var seek = !resume.live && resume.position > RESUME_SLACK_SECONDS && now < resume.position - RESUME_SLACK_SECONDS;
    if (seek) try { player.seekTo(resume.position); } catch (e) {}
    adLog({ type: "session-resume", videoId: resume.videoId, resumed: true, position: seek ? resume.position : now });
  }

  // Retries then steps down when a playing video makes no progress for STALL_MS
  function checkStall(player, video) {
    if (adActive || video.paused || video.ended || video.currentTime !== lastProgressTime) {
      lastProgressTime = video.currentTime;
      lastProgressAt = Date.now();
    } else if (Date.now() - lastProgressAt >= STALL_MS) {
      lastProgressAt = Date.now();
      recoverPlayback(player, "stall");
    }
  }

  function playerState(player) {
    try { return (player.getPlayerStateObject && player.getPlayerStateObject()) || {}; } catch (e) { return {}; }
  }

  // Errors like Something went wrong stop the player without an error on the video element
  // so the player's detailed error event and its error state are both watched
  function onPlayerError(player, detail) {
    if (playerErrorShown) return;
    playerErrorShown = true;
    detail = detail || {};
    adLog({ type: "player-error", videoId: videoIdOf(player), code: detail.errorCode, detail: detail.errorDetail, message: detail.message });
    if (ATTESTATION_ERROR.test(String(detail.errorCode || ""))) return recoverSession(player, "player error " + detail.errorCode);
    recoverPlayback(player, "player error " + (detail.errorCode || "unknown"));
  }

  function watchPlayer(player) {
    if (player.ytkioskWatched) return;
    player.ytkioskWatched = true;
    try {
      player.addEventListener("onDetailedError", function (detail) { onPlayerError(player, detail); });
    } catch (e) {}
  }

  function checkPlayerError(player) {
    if (playerState(player).isError) onPlayerError(player, null);
    else playerErrorShown = false;
  }

  // Steps quality down when too many frames drop while a video plays
  function checkDroppedFrames(player, video) {
    var quality = DROPPED_FRAME_PERCENT > 0 && video.getVideoPlaybackQuality && video.getVideoPlaybackQuality();
    var videoId = videoIdOf(player);
    if (!quality || adActive || video.paused || video.ended) {
      frameWindow = null;
      return;
    }
    if (!frameWindow || frameWindow.video !== video || frameWindow.videoId !== videoId ||
        quality.totalVideoFrames < frameWindow.total) {
      frameWindow = { video: video, videoId: videoId, total: quality.totalVideoFrames,
        dropped: quality.droppedVideoFrames, at: Date.now() };
      return;
    }
    if (Date.now() - frameWindow.at < DROPPED_FRAME_WINDOW_MS) return;
    var frames = quality.totalVideoFrames - frameWindow.total;
    var percent = frames ? (quality.droppedVideoFrames - frameWindow.dropped) / frames * 100 : 0;
    frameWindow = null;
    if (frames >= DROPPED_FRAME_MIN_FRAMES && percent > DROPPED_FRAME_PERCENT) {
      stepDownQuality(player, "dropped " + Math.round(percent) + "%");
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
    var stats = playerStats(player);
    if (!stats.codecs) return;
    codecLoggedFor = videoId;
    adLog({ type: "codec", videoId: videoId, codecs: stats.codecs, resolution: stats.resolution });
  }

  // Logs whether the stream urls of a video carry pcm2=yes once per video and value
  // Morphe found YouTube puts some visitor ids in an attestation A/B test marked by a signed pcm2=yes
  // and those streams stop about a minute in with ump.spsrejectfailure
  // The value is read from the player response and from the stream requests the page makes
  var streamFlagsLogged = {};
  function streamParam(url, name) {
    var match = new RegExp("[?&/]" + name + "[=/]([^&/?#]*)").exec(String(url));
    return match ? decodeURIComponent(match[1]) : null;
  }
  function logStreamFlags(videoId, url, source) {
    if (!videoId || !/^https:\/\/[^/?#]*\.googlevideo\.com[/?]/.test(String(url))) return;
    var pcm2 = streamParam(url, "pcm2");
    if (pcm2) pcm2ByVideo[videoId] = pcm2;
    var key = videoId + "|" + source + "|" + pcm2;
    if (streamFlagsLogged[key]) return;
    streamFlagsLogged[key] = true;
    adLog({ type: "stream-flags", videoId: videoId, source: source, pcm2: pcm2, client: streamParam(url, "c") });
  }
  function logPlayerResponseFlags(player) {
    var response;
    try { response = player.getPlayerResponse && player.getPlayerResponse(); } catch (e) { return; }
    var streaming = response && response.streamingData;
    if (!streaming) return;
    var formats = streaming.adaptiveFormats || [];
    var url = streaming.serverAbrStreamingUrl || (formats[0] && formats[0].url);
    if (url) logStreamFlags(videoIdOf(player), url, "player-response");
  }
  // Logs the attestation requests of the page once per video and kind with their HTTP status
  // The player proves the playback is real with BotGuard (jnn-pa.googleapis.com and att/get)
  // and reports it to /api/stats/atr, and the server stops the stream when that never arrives
  // A status of 0 means the request failed or was blocked
  var ATTESTATION_REQUESTS = [
    ["botguard", /^https:\/\/jnn-pa\.googleapis\.com\//],
    ["att-get", /^https:\/\/[^/?#]*youtube\.com\/youtubei\/v1\/att\/get/],
    ["atr", /^https:\/\/[^/?#]*youtube\.com\/api\/stats\/atr/]
  ];
  var attestationLogged = {};
  function logAttestationRequest(videoId, entry) {
    ATTESTATION_REQUESTS.forEach(function (kind) {
      if (!kind[1].test(String(entry.name))) return;
      var status = typeof entry.responseStatus === "number" ? entry.responseStatus : null;
      var key = videoId + "|" + kind[0] + "|" + status;
      if (attestationLogged[key]) return;
      attestationLogged[key] = true;
      adLog({ type: "attestation-request", videoId: videoId || null, kind: kind[0], status: status });
    });
  }
  try {
    new PerformanceObserver(function (list) {
      var player = findMoviePlayer();
      var videoId = player && videoIdOf(player);
      list.getEntries().forEach(function (entry) {
        logStreamFlags(videoId, entry.name, "request");
        logAttestationRequest(videoId, entry);
      });
    }).observe({ type: "resource", buffered: true });
  } catch (e) {}

  // SponsorBlock skips segments using a SHA-256 hash prefix lookup
  // so the server only learns the first four hex digits of the video ID hash
  // Categories come from the launcher setting as a comma separated list
  var SPONSORBLOCK_SETTING = "__YTKIOSK_SPONSORBLOCK_CATEGORIES__";
  var SPONSORBLOCK_CATEGORIES = /^[a-z_]+(,[a-z_]+)*$/.test(SPONSORBLOCK_SETTING) ? SPONSORBLOCK_SETTING.split(",") : ["sponsor"];
  // The page policy blocks fetching the API from here so sponsorblock-bridge.js does the request
  var SPONSORBLOCK_PREFIX_LENGTH = 4;
  var sponsorSegments = [];
  var sponsorVideoId = null;
  var sponsorRequests = {};
  var sponsorRequestCount = 0;

  window.addEventListener("message", function (event) {
    var data = event.data;
    if (event.source !== window || !data || data.ytkiosk !== "sponsorblock-response") return;
    var resolve = sponsorRequests[data.id];
    if (!resolve) return;
    delete sponsorRequests[data.id];
    resolve(data);
  });

  function requestSponsorSegments(prefix) {
    return new Promise(function (resolve) {
      var id = "sb" + (++sponsorRequestCount);
      sponsorRequests[id] = resolve;
      window.postMessage({ ytkiosk: "sponsorblock-request", id: id, prefix: prefix, categories: SPONSORBLOCK_CATEGORIES }, "*");
    });
  }

  function fetchSponsorSegments(videoId) {
    crypto.subtle.digest("SHA-256", new TextEncoder().encode(videoId))
      .then(function (hash) {
        var hex = Array.prototype.map.call(new Uint8Array(hash), function (b) {
          return ("0" + b.toString(16)).slice(-2);
        }).join("");
        return requestSponsorSegments(hex.slice(0, SPONSORBLOCK_PREFIX_LENGTH));
      })
      .then(function (response) {
        if (videoId !== sponsorVideoId) return;
        var match = (response.videos || []).filter(function (v) { return v.videoID === videoId; })[0];
        sponsorSegments = match ? match.segments.map(function (entry) { return entry.segment; }) : [];
        adLog({ type: "sponsorblock", videoId: videoId, segments: sponsorSegments.length, error: response.error });
      })
      .catch(function () { if (videoId === sponsorVideoId) sponsorSegments = []; });
  }

  function skipSponsorSegments(player) {
    var videoId = videoIdOf(player);
    if (!videoId) return;

    if (videoId !== sponsorVideoId) {
      sponsorVideoId = videoId;
      sponsorSegments = [];
      fetchSponsorSegments(videoId);
      return;
    }

    var t = playerTime(player);
    if (!sponsorSegments.length || t === null) return;
    for (var i = 0; i < sponsorSegments.length; i++) {
      var seg = sponsorSegments[i];
      if (t >= seg[0] && t < seg[1] - 0.25) {
        player.seekTo(seg[1], true);
        adLog({ type: "sponsorblock-skip", videoId: videoId, from: t, to: seg[1] });
        break;
      }
    }
  }

  // Detects ads by stream debug info or on screen labels then presses Skip while seeking past or fast forwarding muted
  // Every detection is logged under ytkiosk-adlog
  var AD_LOG_KEY = "ytkiosk-adlog";
  var AD_LOG_MAX = 150;
  var AD_TEXT = /^(skip( ads?)?|ad(\s*[\u00b7:.]?\s*\d+(\s*of\s*\d+)?)?|sponsored)$/i;
  var SKIP_TEXT = /^skip( ads?)?$/i;
  var adActive = false;
  var adStartedAt = 0;
  var adActions = [];
  var skipPressTime = null;
  var skipDone = false;
  var lastAdSeekAt = 0;
  var savedRate = null;
  var savedMuted = null;
  var probedPlayer = false;
  var AD_END_GRACE_TICKS = 2;
  var AD_RESUME_DELAY_MS = 500;
  var AD_TICK_MS = 1000;
  var SKIP_TICK_MS = 250;
  var CONTENT_SAMPLES_MAX = 12;
  var adQuietTicks = 0;
  var contentSamples = [];
  var resumePoint = null;
  var videoStart = { videoId: null, time: 0 };
  var pendingMuted = null;

  function adLog(entry) {
    try {
      entry.at = new Date().toISOString();
      var log = JSON.parse(localStorage.getItem(AD_LOG_KEY) || "[]");
      log.push(entry);
      localStorage.setItem(AD_LOG_KEY, JSON.stringify(log.slice(-AD_LOG_MAX)));
    } catch (e) {}
  }

  function playerStats(player) {
    try { return (player.getStatsForNerds && player.getStatsForNerds()) || {}; } catch (e) { return {}; }
  }

  function playerDebugInfo(player) {
    return playerStats(player).debug_info || "";
  }

  // Logs which player APIs exist once per page load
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

  function videoData(player) {
    try { return player.getVideoData() || {}; } catch (e) { return {}; }
  }

  function videoIdOf(player) {
    return videoData(player).video_id;
  }

  // Records where a video started the first time its ID shows up which is the pre-roll rewind target
  function noteVideoStart(player) {
    var videoId = videoIdOf(player);
    if (!videoId || videoId === videoStart.videoId) return;
    videoStart = { videoId: videoId, time: playerTime(player) || 0 };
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
  // Also re-mutes during ads and steps quality down on errors or REBUFFER_LIMIT rebuffers in REBUFFER_WINDOW_MS
  // Decode and unsupported format errors step down at once and other errors get one retry first
  var MEDIA_ERR_DECODE = 3;
  var MEDIA_ERR_SRC_NOT_SUPPORTED = 4;
  function watchVideo(video) {
    if (video.ytkioskWatched) return;
    video.ytkioskWatched = true;
    video.addEventListener("error", function () {
      var error = video.error || {};
      var player = findMoviePlayer();
      adLog({ type: "video-error", code: error.code, message: error.message, videoId: player && videoIdOf(player) });
      if (!player) return;
      if (error.code === MEDIA_ERR_DECODE || error.code === MEDIA_ERR_SRC_NOT_SUPPORTED) stepDownQuality(player, "error " + error.code);
      else recoverPlayback(player, "error " + error.code);
    });
    ["seeking", "loadstart", "emptied"].forEach(function (type) {
      video.addEventListener(type, function () { lastJumpAt = Date.now(); });
    });
    video.addEventListener("waiting", function () {
      var now = Date.now();
      if (!REBUFFER_LIMIT || adActive || video.paused || now - lastJumpAt < REBUFFER_GRACE_MS) return;
      rebuffers = rebuffers.filter(function (t) { return now - t < REBUFFER_WINDOW_MS; }).concat(now);
      if (rebuffers.length < REBUFFER_LIMIT) return;
      rebuffers = [];
      var player = findMoviePlayer();
      if (player) stepDownQuality(player, "rebuffering");
    });
    video.addEventListener("volumechange", function () {
      if (adActive && !video.muted) video.muted = true;
    });
    video.addEventListener("timeupdate", function () {
      var player = findMoviePlayer();
      if (!player) return;
      noteVideoStart(player);
      if (adActive) return;
      if (isSsapAd(player)) handleAds(player, 0);
      else sampleContent(player);
    });
  }

  function setPlaying(player, video, playing) {
    try {
      var method = playing ? "playVideo" : "pauseVideo";
      if (typeof player[method] === "function") player[method]();
      else if (playing) video.play();
      else video.pause();
    } catch (e) {}
  }

  function isLive(player, video) {
    return !!videoData(player).isLive || !!video && video.duration === Infinity;
  }

  function seekToLiveHead(player) {
    if (typeof player.seekToLiveHead === "function") return player.seekToLiveHead();
    var progress = player.getProgressState && player.getProgressState();
    if (progress && progress.seekableEnd > 0) player.seekTo(progress.seekableEnd, true);
  }

  // Restores playback and rewinds any overskip to where the content left off or the start
  // Livestreams jump to the live edge instead
  // Stays muted through the rewind and pauses AD_RESUME_DELAY_MS before unmuting and resuming
  function endAd(player, video) {
    var videoId = videoIdOf(player);
    var wasPlaying = !video.paused;
    if (wasPlaying) setPlaying(player, video, false);
    adActive = false;
    adQuietTicks = 0;
    video.playbackRate = savedRate;
    pendingMuted = savedMuted;
    savedRate = savedMuted = null;
    var resumeAt = resumePoint && resumePoint.videoId === videoId ? resumePoint.time
      : videoStart.videoId === videoId ? videoStart.time : 0;
    var endTime = playerTime(player);
    var live = isLive(player, video);
    try {
      if (adActions.length) {
        if (live) {
          seekToLiveHead(player);
          adActions.push("live-edge");
        } else if (endTime > resumeAt + 1) {
          player.seekTo(resumeAt, true);
          adActions.push("rewind");
        }
      }
    } catch (e) {}
    setTimeout(function finishSkip() {
      if (video.seeking) return video.addEventListener("seeked", finishSkip, { once: true });
      if (!adActive && pendingMuted !== null) video.muted = pendingMuted;
      pendingMuted = null;
      if (wasPlaying) setPlaying(player, video, true);
    }, AD_RESUME_DELAY_MS);
    adLog({
      type: "ad-end",
      secs: Math.round((Date.now() - adStartedAt) / 1000),
      actions: adActions,
      playerTime: endTime,
      videoTime: video.currentTime,
      resumeAt: resumeAt,
      live: live
    });
  }

  // lagMs is how long the ad may have played before this call noticed it
  // leaves is an optional textLeaves result to reuse instead of walking the page again
  function handleAds(player, lagMs, leaves) {
    var video = videoOf(player);
    if (!video) return;
    probePlayer(player);
    watchVideo(video);
    noteVideoStart(player);

    var signals = [];
    if (isSsapAd(player)) signals.push("ssap");
    // Text checks only while something is actually playing, so a "Sponsored"
    // tile on the home screen can't trip this.
    if (!video.paused) {
      var adText = findLeafByText(AD_TEXT, leaves);
      if (adText) signals.push("text:" + adText.textContent.trim().slice(0, 20));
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
      savedMuted = pendingMuted !== null ? pendingMuted : video.muted;
      pendingMuted = null;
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

  // Presses Enter on Skip like a remote since a scripted click skips without starting the video
  // Stops once the ad video jumps back which means the skip went through and starts over for the next Skip
  function pressSkip(leaves) {
    var label = findLeafByText(SKIP_TEXT, leaves);
    if (!label) {
      skipPressTime = null;
      skipDone = false;
      return;
    }
    if (skipDone) return;
    var player = findMoviePlayer();
    var video = player && videoOf(player);
    if (!video) return;
    if (skipPressTime !== null && video.currentTime < skipPressTime) {
      skipDone = true;
      return;
    }
    var button = closestAncestor(label, 6, isButtonLike) || label;
    var focused = document.activeElement;
    pressEnter(focused && button.contains(focused) ? focused : button);
    skipPressTime = video.currentTime;
    if (adActions.indexOf("skip-press") === -1) adActions.push("skip-press");
  }

  function pressEnter(el) {
    ["keydown", "keyup"].forEach(function (type) {
      var event = new KeyboardEvent(type, { key: "Enter", code: "Enter", bubbles: true, cancelable: true });
      Object.defineProperty(event, "keyCode", { get: function () { return 13; } });
      Object.defineProperty(event, "which", { get: function () { return 13; } });
      el.dispatchEvent(event);
    });
  }

  // Finds page text by its visible words since the TV interface uses hashed class names
  function textLeaves() {
    var all = document.querySelectorAll("*");
    var leaves = [];
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      var text = el.children.length === 0 && el.textContent && el.textContent.trim();
      if (text) leaves.push({ el: el, text: text });
    }
    return leaves;
  }
  function findLeavesByText(pattern, leaves) {
    return (leaves || textLeaves())
      .filter(function (leaf) { return pattern.test(leaf.text); })
      .map(function (leaf) { return leaf.el; });
  }
  function isButtonLike(el) {
    return /button/i.test(el.tagName);
  }

  // First of el and its ancestors up to levels elements in total that passes the test
  function closestAncestor(el, levels, test) {
    for (var i = 0; i < levels && el; i++, el = el.parentElement) {
      if (el.tagName && test(el)) return el;
    }
    return null;
  }

  function findLeafByText(pattern, leaves) {
    return findLeavesByText(pattern, leaves)[0] || null;
  }

  // Hides the Shorts shelf but not the Shorts nav entry by looking for a shelf ancestor
  function hideShortsShelf(leaves) {
    var headings = findLeavesByText(/^shorts$/i, leaves);
    for (var h = 0; h < headings.length; h++) {
      var shelf = closestAncestor(headings[h], 8, function (el) { return /shelf/i.test(el.tagName); });
      if (shelf) shelf.style.display = "none";
    }
  }

  // Clicks the focused button on the Are you still watching prompt once per appearance
  var dismissedStillWatching = false;
  function buttonIn(root) {
    var focused = root.querySelector && root.querySelector("[focused]");
    if (focused) return focused;
    var all = root.querySelectorAll ? root.querySelectorAll("*") : [];
    for (var i = 0; i < all.length; i++) {
      if (isButtonLike(all[i])) return all[i];
    }
    return null;
  }
  function dismissStillWatchingPrompt(leaves) {
    var heading = findLeafByText(/are you still watching/i, leaves);
    if (!heading) {
      dismissedStillWatching = false;
      return;
    }
    if (dismissedStillWatching) return;
    var container = closestAncestor(heading, 10, buttonIn);
    if (!container) return;
    buttonIn(container).click();
    dismissedStillWatching = true;
  }

  // Hides the mouse cursor after a few idle seconds and shows it again on movement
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
  function onMouseActivity() {
    lastMouseActivity = Date.now();
    if (cursorHidden) showCursor();
  }
  window.addEventListener("mousemove", onMouseActivity);
  window.addEventListener("mousedown", onMouseActivity);
  setInterval(function () {
    if (!cursorHidden && Date.now() - lastMouseActivity >= CURSOR_IDLE_MS) hideCursor();
  }, 200);

  // youtube.com/tv is a single-page app, videos change without a full
  // navigation, so keep re-asserting rather than running this once.
  setInterval(function () {
    var player = findMoviePlayer();
    if (!player) return;
    watchPlayer(player);
    resumeAfterSessionReload(player);
    forceHighestQuality(player);
    logPlaybackCodec(player);
    logPlayerResponseFlags(player);
    skipSponsorSegments(player);
    checkPlayerError(player);
    var video = videoOf(player);
    if (!video) return;
    checkStall(player, video);
    checkDroppedFrames(player, video);
  }, 1500);

  // Page text checks share one walk of the page per second
  // During ads the walk runs every SKIP_TICK_MS so Skip is pressed soon after it becomes active
  var textTicks = 0;
  setInterval(function () {
    var fullCheck = ++textTicks % (AD_TICK_MS / SKIP_TICK_MS) === 0;
    if (!fullCheck && (!adActive || skipDone)) return;
    var leaves = textLeaves();
    if (fullCheck) {
      hideShortsShelf(leaves);
      dismissStillWatchingPrompt(leaves);
      var player = findMoviePlayer();
      if (player) handleAds(player, AD_TICK_MS, leaves);
    }
    if (adActive) pressSkip(leaves);
  }, SKIP_TICK_MS);

  // Exit menu opened by holding L3 and R3 or Escape and Enter in the top frame only
  // Choosing Exit writes the launch token to the page title which gets Brave closed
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

  // Hides the controller from the page while the exit menu is open and until its buttons are released
  var originalGetGamepads = null;
  try {
    if (navigator.getGamepads) {
      originalGetGamepads = navigator.getGamepads.bind(navigator);
      Navigator.prototype.getGamepads = function () {
        return padsBlocked ? [] : originalGetGamepads();
      };
    }
  } catch (e) {}

  function setExitChoice(choice) {
    exitChoice = choice;
    renderExitChoice();
  }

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
    setExitChoice(0); // default to the safe option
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
      setExitChoice(0);
    } else if (e.key === "ArrowRight" || e.key === "ArrowDown") {
      setExitChoice(1);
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
      if (edge("left") || edge("up")) setExitChoice(0);
      if (edge("right") || edge("down")) setExitChoice(1);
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
