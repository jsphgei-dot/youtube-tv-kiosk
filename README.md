# YouTube TV Kiosk

A controller friendly `youtube.com/tv` kiosk launched from Steam Big Picture. It runs Brave in kiosk mode with a small extension (`shared/inject.js`) that:

* forces the best quality, falling back to 1080p and then 720p for videos that error, stall or drop too many frames (for example AV1 4K on GPUs without AV1 decode)
* skips ads (muted, rewinding any overshoot) and SponsorBlock sponsor segments
* hides Shorts, dismisses "Are you still watching?", and hides an idle cursor

Each release has a zip per platform that includes uBlock Origin.

## Linux setup

Needs the Brave and AntiMicroX flatpaks. `wmctrl` is optional (focuses the window on launch).

1. Copy `youtube-tv-kiosk.sh` and `inject.js` to `~/.local/bin/`, and make the script executable.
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

## Settings

**Dropped frame threshold** (default 20). When more than this percent of frames drop over 10 seconds of playback, the video falls back to a lower quality. If playback looks fine to you at a higher drop rate, raise it, or set it to 0 to turn the check off.

* Linux: put `YTKIOSK_DROPPED_FRAME_PERCENT=35 %command%` in the Steam launch options.
* Windows: add `-DroppedFramePercent 35` to the launch options.

## Development

Run `npm install` once. A pre-commit hook then runs `npm test` (syntax checks and simulation tests of `inject.js`) and blocks `.env` files.

## Notes

* Keep the spoofed PS4 user agent stable. Switching TV identities on one Google account can get playback throttled.
* Personal project. Ad blocking and user agent spoofing may conflict with YouTube's Terms of Service, so use at your own discretion. uBlock Origin is GPLv3 and ships with its license. SponsorBlock data comes from its public API.
* Troubleshooting data (ads, codecs, errors, fallbacks) is logged to localStorage under `ytkiosk-adlog`.
