# YouTube TV Kiosk

A controller friendly `youtube.com/tv` kiosk launched from Steam Big Picture. It runs Brave in kiosk mode with a small extension (`shared/inject.js`) that:

* forces the best quality (or a maximum you set), falling back two steps for videos that error, stall, rebuffer or drop too many frames
* skips ads (muted, rewinding any overshoot) and SponsorBlock sponsor segments
* hides Shorts, dismisses "Are you still watching?", and hides an idle cursor

Each release has a zip per platform that includes uBlock Origin.

## Linux setup

Needs the Brave and AntiMicroX flatpaks. `wmctrl` is optional (focuses the window on launch).

1. Copy `youtube-tv-kiosk.sh`, `youtube-tv-adlog` and `inject.js` to `~/.local/bin/`, and make both scripts executable.
2. Copy `youtube-tv.gamecontroller.amgp` to your home folder.
3. Copy `ublock-origin` to `~/.var/app/com.brave.Browser/data/ublock-origin`.
4. Add the script to Steam as a non Steam game, with Steam Input set to "Forced Off".

## Windows setup

Needs Brave.

1. Extract the zip anywhere.
2. In Steam, add `youtube-tv-kiosk.exe` as a non Steam game.
3. Give it a Steam Input layout that maps the controller to the arrow keys, Enter and Escape. Or, to use AntiMicroX, add `-AntiMicroX "C:\path\to\antimicrox.exe"` to the launch options and set Steam Input to "Forced Off".

The launcher source is in `launcher/` (rebuild with `build-launcher.cmd`). It is unsigned, so SmartScreen may warn the first time.

## Exiting

Hold **L3 + R3** for a second, or hold **Escape + Enter** (A + B with the AntiMicroX profile). Pick Exit in the popup. Cancel is the default.

L3 + R3 is used because every controller layout has it. If the machine also runs a global L3 + R3 close helper (like `l3r3-quit` on the original laptop), the helper closes the kiosk instantly instead, and this menu won't appear. That's intended: the menu keeps the same combo working on standalone installs.

## Settings

Set these in the Steam launch options. On Linux use `NAME=value %command%` (for example `YTKIOSK_MAX_QUALITY=1080 %command%`). On Windows add `-Name value` (for example `-MaxQuality 1080`).

| Linux | Windows | Default | What it does |
|---|---|---|---|
| `YTKIOSK_MAX_QUALITY` | `-MaxQuality` | best available | Highest quality to request: 2160, 1440, 1080, 720, 480 or 360. Use it if your connection can't keep up with 4K. Fallbacks step down from here. |
| `YTKIOSK_DROPPED_FRAME_PERCENT` | `-DroppedFramePercent` | 20 | Drop to a lower quality when more than this percent of frames drop over 10 seconds. Raise it if playback looks fine to you. 0 turns it off. |
| `YTKIOSK_REBUFFER_LIMIT` | `-RebufferLimit` | 3 | Drop to a lower quality after this many buffering pauses within a minute (pauses right after a seek or skip don't count). 0 turns it off. |

A video that stalls for 10 seconds or errors always falls back, whatever these are set to.

## Development

Run `npm install` once. A pre-commit hook then runs `npm test` (syntax checks and simulation tests of `inject.js`) and blocks `.env` files.

## Notes

* Keep the spoofed PS4 user agent stable. Switching TV identities on one Google account can get playback throttled.
* Personal project. Ad blocking and user agent spoofing may conflict with YouTube's Terms of Service, so use at your own discretion. uBlock Origin is GPLv3 and ships with its license. SponsorBlock data comes from its public API.

## Troubleshooting log

The kiosk logs ads, skips, codecs, errors and fallbacks to its Brave profile (localStorage under `ytkiosk-adlog`). Each platform has a reader that prints the newest entries with local times. It works whether or not the kiosk is running, and it only reads the profile.

* Linux: run `youtube-tv-adlog` (needs Python 3). `-n 100` shows the last 100 entries (`-n 0` shows all), `--json` prints the raw entries, and `--profile DIR` reads a different profile folder.
* Windows: run `youtube-tv-adlog.cmd` from the extracted zip. `-Count 100` shows the last 100 entries (`-Count 0` shows all), `-Json` prints the raw entries, and `-ProfileDir DIR` reads a different profile folder.

Brave writes the log a few seconds after each event, so the very last entry can lag slightly.

---

<sub>this code was made using ai assistance</sub>
