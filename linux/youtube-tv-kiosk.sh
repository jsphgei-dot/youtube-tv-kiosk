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
# The screen/DPR spoof in inject.js turned out not to be the real fix for anything;
# the actual quality ceiling was tied to the spoofed user-agent below (see its
# comment). Left in place since it's harmless and may still affect the app's
# own "auto" quality heuristic before this extension's own force-quality call
# kicks in.
EXT_DIR="$HOME/.var/app/com.brave.Browser/data/force-4k-ext"
mkdir -p "$EXT_DIR"

# Shared page script next to this file or in the repo shared folder
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
INJECT_SRC="$SCRIPT_DIR/inject.js"
[ -f "$INJECT_SRC" ] || INJECT_SRC="$SCRIPT_DIR/../shared/inject.js"
if [ ! -f "$INJECT_SRC" ]; then
  echo "Error: inject.js not found next to $0" >&2
  exit 1
fi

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

# Random per-launch token the exit popup writes into the page title
EXIT_TOKEN="ytkiosk-exit-$(tr -d '-' < /proc/sys/kernel/random/uuid)"
sed "s/__YTKIOSK_EXIT_TOKEN__/$EXIT_TOKEN/g" "$INJECT_SRC" > "$EXT_DIR/inject.js"
sed -i "s/__YTKIOSK_EXIT_TOKEN__/$EXIT_TOKEN/g" "$EXT_DIR/exit-bridge.js"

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
