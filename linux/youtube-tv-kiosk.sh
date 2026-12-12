#!/usr/bin/env bash
# Kiosk mode YouTube TV for Steam Big Picture on KDE Wayland
# AntiMicroX maps the controller to keys so set Steam Input to Forced Off

# Keeps the screen and system awake while the kiosk runs
if [ -z "$YTKIOSK_INHIBITED" ]; then
  export YTKIOSK_INHIBITED=1
  exec systemd-inhibit --what=idle:sleep --who="YouTube Kiosk" --why="Media playback" "$0" "$@"
fi

# Shows why the kiosk stopped as a notification and keeps it in an error log that other tools can read
ERROR_LOG="${XDG_STATE_HOME:-$HOME/.local/state}/youtube-tv-kiosk/errors.jsonl"
json() {
  local s=${1//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "${s//$'\n'/ }"
}
fail() {
  local title=${2:-"YouTube TV couldn't start"}
  echo "Error: $1" >&2
  notify-send -a "YouTube TV" -i dialog-error "$title" "$1" 2>/dev/null || true
  mkdir -p "$(dirname "$ERROR_LOG")" &&
    printf '{"time": %s, "title": %s, "detail": %s}\n' "$(date +%s)" "$(json "$title")" "$(json "$1")" >> "$ERROR_LOG"
  exit 1
}

# A program that installs the kiosk can keep Brave and AntiMicroX in a Flatpak installation of its own, which is used
# when it has the app, so a copy installed by hand still works
FLATPAK_INSTALLATION=""
while [ $# -gt 0 ]; do
  case "$1" in
    --flatpak-installation) FLATPAK_INSTALLATION=${2:-}; shift 2 || shift ;;
    *) echo "Warning: ignoring unknown option $1" >&2; shift ;;
  esac
done
flatpak_run() {
  if [ -n "$FLATPAK_INSTALLATION" ] && flatpak info --installation="$FLATPAK_INSTALLATION" "$1" >/dev/null 2>&1; then
    flatpak run --installation="$FLATPAK_INSTALLATION" "$@"
  else
    flatpak run "$@"
  fi
}

INSTALLED=$(flatpak list --app --columns=application 2>/dev/null)
for app in com.brave.Browser:Brave io.github.antimicrox.antimicrox:AntiMicroX; do
  grep -qx "${app%%:*}" <<< "$INSTALLED" || fail "${app#*:} isn't installed. Install the ${app%%:*} Flatpak from Flathub."
done

PROFILE_DIR="$HOME/.var/app/com.brave.Browser/config/youtube-tv-profile"
mkdir -p "$PROFILE_DIR" || fail "Couldn't create the Brave profile folder $PROFILE_DIR."
[ -f "$HOME/youtube-tv.gamecontroller.amgp" ] || fail "The controller profile is missing at $HOME/youtube-tv.gamecontroller.amgp."

# Stops any AntiMicroX left over from a run that was killed before cleanup
flatpak kill io.github.antimicrox.antimicrox 2>/dev/null
sleep 0.5

start_antimicrox() {
  flatpak_run io.github.antimicrox.antimicrox \
    --profile "$HOME/youtube-tv.gamecontroller.amgp" \
    --tray --hidden &
}

# Lists the connected controllers by their joystick device nodes
connected_pads() {
  { ls /dev/input/by-id/ 2>/dev/null | grep -- '-event-joystick$'; ls -d /dev/input/js* 2>/dev/null; } | sort
}

# AntiMicroX gives the profile only to the controllers connected when it starts,
# so a pad that connects later restarts it, 2 seconds on so AntiMicroX can see the new pad
KNOWN_PADS=$(connected_pads)
start_antimicrox
ANTIMICROX_PID=$!
(
  known=$KNOWN_PADS
  while sleep 2; do
    now=$(connected_pads)
    if [ -n "$(comm -13 <(echo "$known") <(echo "$now"))" ]; then
      sleep 2
      flatpak kill io.github.antimicrox.antimicrox 2>/dev/null
      sleep 0.5
      start_antimicrox
      now=$(connected_pads)
    fi
    known=$now
  done
) &
PAD_WATCH_PID=$!
trap 'kill "$PAD_WATCH_PID" "$ANTIMICROX_PID" 2>/dev/null; flatpak kill io.github.antimicrox.antimicrox 2>/dev/null' EXIT

# Clears singleton locks a killed run can leave behind so Brave reuses this profile
rm -f "$PROFILE_DIR/SingletonLock" "$PROFILE_DIR/SingletonSocket" "$PROFILE_DIR/SingletonCookie"

# Extension rebuilt on every launch from inject.js, the SponsorBlock bridge and the Linux exit helpers
# Lives under the Brave flatpak data dir because the sandbox cannot see other host paths
EXT_DIR="$HOME/.var/app/com.brave.Browser/data/force-4k-ext"
mkdir -p "$EXT_DIR" || fail "Couldn't create the extension folder $EXT_DIR."

# Shared page script next to this file or in the repo shared folder
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
INJECT_SRC="$SCRIPT_DIR/inject.js"
[ -f "$INJECT_SRC" ] || INJECT_SRC="$SCRIPT_DIR/../shared/inject.js"
[ -f "$INJECT_SRC" ] || fail "inject.js is missing next to $0."

# Unpacked uBlock Origin release folder which catches TV interface ads Brave Shields misses
UBO_DIR="$HOME/.var/app/com.brave.Browser/data/ublock-origin"

cat > "$EXT_DIR/manifest.json" <<'EOF'
{
  "manifest_version": 3,
  "name": "Force YouTube Highest Quality + SponsorBlock + Ad Skip",
  "version": "1.7",
  "permissions": ["declarativeNetRequest", "cookies"],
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
    },
    {
      "matches": ["https://www.youtube.com/*"],
      "js": ["exit-bridge.js"],
      "run_at": "document_start"
    }
  ],
  "background": { "service_worker": "__YTKIOSK_WORKER__" }
}
EOF

# Random per-launch token the exit popup writes into the page title
EXIT_TOKEN="ytkiosk-exit-$(tr -d '-' < /proc/sys/kernel/random/uuid)"

# Closes every Brave window once the exit popup puts this launch's token in the page title
cat > "$EXT_DIR/exit-bridge.js" <<EOF
var exitPoll = setInterval(function () {
  if (document.title !== "$EXIT_TOKEN") return;
  clearInterval(exitPoll);
  chrome.runtime.sendMessage("ytkiosk-exit");
}, 250);
EOF

cat > "$EXT_DIR/background.js" <<'EOF'
importScripts("sponsorblock-background.js", "client-hints.js");
chrome.runtime.onMessage.addListener(function (message) {
  if (message !== "ytkiosk-exit") return;
  chrome.windows.getAll(function (windows) {
    windows.forEach(function (w) { chrome.windows.remove(w.id); });
  });
});
EOF

# Dropped frame percent that triggers a quality fallback with 0 turning the check off
DROPPED_FRAME_PERCENT="${YTKIOSK_DROPPED_FRAME_PERCENT:-20}"
if ! [[ "$DROPPED_FRAME_PERCENT" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
  echo "Warning: YTKIOSK_DROPPED_FRAME_PERCENT must be a number, using 20." >&2
  DROPPED_FRAME_PERCENT=20
fi
# Rebuffers within a minute that trigger a quality fallback with 0 turning the check off
REBUFFER_LIMIT="${YTKIOSK_REBUFFER_LIMIT:-3}"
if ! [[ "$REBUFFER_LIMIT" =~ ^[0-9]+$ ]]; then
  echo "Warning: YTKIOSK_REBUFFER_LIMIT must be a whole number, using 3." >&2
  REBUFFER_LIMIT=3
fi
# Highest quality to request such as 1080 for slower connections and empty means the best available
MAX_QUALITY="${YTKIOSK_MAX_QUALITY:-}"
case "$MAX_QUALITY" in
  ""|2160|1440|1080|720|480|360) ;;
  *)
    echo "Warning: YTKIOSK_MAX_QUALITY must be 2160, 1440, 1080, 720, 480 or 360, using the best available." >&2
    MAX_QUALITY=""
    ;;
esac
# SponsorBlock categories to skip as a comma separated list
SPONSORBLOCK_CATEGORY="(sponsor|selfpromo|interaction|intro|outro|preview|hook|filler|music_offtopic)"
SPONSORBLOCK_CATEGORIES="${YTKIOSK_SPONSORBLOCK_CATEGORIES:-sponsor}"
if ! [[ "$SPONSORBLOCK_CATEGORIES" =~ ^$SPONSORBLOCK_CATEGORY(,$SPONSORBLOCK_CATEGORY)*$ ]]; then
  echo "Warning: YTKIOSK_SPONSORBLOCK_CATEGORIES must be a comma separated list of SponsorBlock categories, using sponsor." >&2
  SPONSORBLOCK_CATEGORIES=sponsor
fi
# Days a saved quality fallback lasts with 0 keeping it for good
FALLBACK_DAYS="${YTKIOSK_FALLBACK_DAYS:-1}"
if ! [[ "$FALLBACK_DAYS" =~ ^[0-9]+$ ]]; then
  echo "Warning: YTKIOSK_FALLBACK_DAYS must be a whole number, using 1." >&2
  FALLBACK_DAYS=1
fi
# User agent preset or a full user agent string
# YouTube serves its TV interface only to TV and console user agents and client-hints.js matches the hints to it
# ps4 is the default and changing it makes the account look like a new TV device so switch rarely
UA_PS4="Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; youtube-tv-kiosk/1.0"
# ps4firefox wiiu and tizen are the TV client user agents Morphe uses (MorpheApp/morphe-patches ClientType.java)
UA_PS4FIREFOX="Mozilla/5.0 (PS4; Leanback Shell) Gecko/20100101 Firefox/65.0 LeanbackShell/01.00.01.75 Sony PS4/ (PS4, , no, CH)"
UA_WIIU="Mozilla/5.0 (Nintendo WiiU) AppleWebKit/534.52 (KHTML, like Gecko) NX/2.1.0.8.23 NintendoBrowser/1.1.0.7579.EU"
UA_TIZEN="Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1"
UA_COBALT27="Mozilla/5.0 (X11; Linux x86_64) Cobalt/27.lts.3.1040976-gold (unlike Gecko) v8/13.8.258.54-jit gles Starboard/18, YouTubeTVKiosk_DESKTOP_x8664_2026/1.0 (YouTubeTVKiosk, Linux) youtube-tv-kiosk/1.0"
USER_AGENT_SETTING="${YTKIOSK_USER_AGENT:-ps4}"
case "$USER_AGENT_SETTING" in
  ps4) USER_AGENT="$UA_PS4" ;;
  cobalt27) USER_AGENT="$UA_COBALT27" ;;
  ps4firefox) USER_AGENT="$UA_PS4FIREFOX" ;;
  wiiu) USER_AGENT="$UA_WIIU" ;;
  tizen) USER_AGENT="$UA_TIZEN" ;;
  Mozilla/*)
    USER_AGENT="$USER_AGENT_SETTING"
    case "$USER_AGENT" in
      *Cobalt/*|*"Leanback Shell"*|*SMART-TV*|*Nintendo*) ;;
      *) echo "Warning: the user agent does not look like a TV or console, so YouTube may not serve its TV interface." >&2 ;;
    esac
    ;;
  *)
    echo "Warning: YTKIOSK_USER_AGENT must be ps4, cobalt27, ps4firefox, wiiu, tizen or a full user agent starting with Mozilla/, using ps4." >&2
    USER_AGENT="$UA_PS4"
    ;;
esac
sed -e "s/__YTKIOSK_EXIT_TOKEN__/$EXIT_TOKEN/g" \
  -e "s/__YTKIOSK_DROPPED_FRAME_PERCENT__/$DROPPED_FRAME_PERCENT/g" \
  -e "s/__YTKIOSK_MAX_QUALITY__/$MAX_QUALITY/g" \
  -e "s/__YTKIOSK_REBUFFER_LIMIT__/$REBUFFER_LIMIT/g" \
  -e "s/__YTKIOSK_SPONSORBLOCK_CATEGORIES__/$SPONSORBLOCK_CATEGORIES/g" \
  -e "s/__YTKIOSK_FALLBACK_DAYS__/$FALLBACK_DAYS/g" \
  "$INJECT_SRC" > "$EXT_DIR/inject.js"

# SponsorBlock lookups run in the extension since the page policy blocks them in inject.js
# client-hints.js and its rules make the client hints match the user agent below
for file in sponsorblock-bridge.js sponsorblock-background.js client-hints.js client-hints-rules.json; do
  cp "$(dirname "$INJECT_SRC")/$file" "$EXT_DIR/$file" || fail "$file is missing next to inject.js."
done

# Brave keeps running a command line extension's first service worker even after a version bump
# so the worker is named after its contents and every change loads as a new worker
WORKER="background-$(cat "$EXT_DIR/background.js" "$EXT_DIR/sponsorblock-background.js" "$EXT_DIR/client-hints.js" | sha256sum | cut -c1-12).js"
rm -f "$EXT_DIR"/background-*.js
mv "$EXT_DIR/background.js" "$EXT_DIR/$WORKER"
sed -i "s/__YTKIOSK_WORKER__/$WORKER/" "$EXT_DIR/manifest.json"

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

# The user agent comes from YTKIOSK_USER_AGENT above
# GPU and VA-API flags give a smooth interface and hardware video decode on AMD
flatpak_run com.brave.Browser \
  --ozone-platform=x11 \
  --kiosk \
  --enable-gpu-rasterization \
  --enable-zero-copy \
  --ignore-gpu-blocklist \
  --enable-features=VaapiVideoDecoder,VaapiIgnoreDriverChecks \
  --load-extension="$LOAD_EXTS" \
  --disable-extensions-except="$LOAD_EXTS" \
  --user-data-dir="$PROFILE_DIR" \
  --user-agent="$USER_AGENT" \
  --autoplay-policy=no-user-gesture-required \
  --password-store=basic \
  --no-first-run \
  --disable-features=TranslateUI \
  "https://www.youtube.com/tv" &
BROWSER_PID=$!
STARTED=$SECONDS

# Moves keyboard focus to the kiosk window once it appears since Big Picture can keep it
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
STATUS=$?
# Reports Brave failing in its first 15 seconds and leaves later exits alone
if [ "$STATUS" -ne 0 ] && [ $((SECONDS - STARTED)) -lt 15 ]; then
  fail "Brave closed right after starting with exit code $STATUS. Run youtube-tv-kiosk.sh in a terminal to see why."
fi
