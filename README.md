# YouTube TV Kiosk

A controller friendly `youtube.com/tv` kiosk launched from Steam Big Picture. It runs Brave in kiosk mode with a small extension (`shared/inject.js`) that:

* asks for the best quality (or a maximum you set) while letting the player drop down by itself, retries a video that errors or stalls once, and falls back two steps for videos that keep failing, rebuffer or drop too many frames
* recovers from YouTube's attestation rejection ("Something went wrong" about a minute in) with a fresh session instead of a lower quality
* makes the browser's client hints match the spoofed Cobalt user agent
* skips ads (muted, pressing Skip as soon as it appears, rewinding any overshoot or jumping back to the live edge on livestreams) and SponsorBlock segments
* hides Shorts, dismisses "Are you still watching?", and hides an idle cursor
* keeps the screen and system awake while it runs (`systemd-inhibit` on Linux, the Windows power request API on Windows)

Each release has a zip per platform that includes uBlock Origin.

## Linux setup

Needs the Brave and AntiMicroX flatpaks. `wmctrl` is optional (focuses the window on launch).

1. Copy `youtube-tv-kiosk.sh`, `youtube-tv-adlog`, `inject.js`, `sponsorblock-bridge.js` and `sponsorblock-background.js` to `~/.local/bin/`, and make both scripts executable.
2. Copy `youtube-tv.gamecontroller.amgp` to your home folder.
3. Copy `ublock-origin` to `~/.var/app/com.brave.Browser/data/ublock-origin`.
4. Add the script to Steam as a non Steam game, with Steam Input set to "Forced Off".

Pass `--flatpak-installation NAME` to run Brave and AntiMicroX from that Flatpak installation when it has them, as HTPC Suite does to keep its own copies apart from yours. Without it, or when the installation lacks an app, the kiosk runs the copy `flatpak run` finds.

## Windows setup

Needs Brave and AntiMicroX (`winget install AntiMicroX.antimicrox`).

1. Extract the zip anywhere.
2. In Steam, add `youtube-tv-kiosk.exe` as a non Steam game.
3. Set its Steam Input to "Forced Off".

The launcher starts AntiMicroX with the included profile and stops it when the kiosk closes, the same as on Linux. It finds AntiMicroX in its usual install folders or on PATH. Pass `-AntiMicroX "C:\path\to\antimicrox.exe"` for another location, or `-NoAntiMicroX` to use a Steam Input layout that maps the controller to the arrow keys, Enter and Escape instead.

The kiosk keeps its own data (its Brave profile with your YouTube login, the extension it writes and the AntiMicroX PID) in `%LOCALAPPDATA%\YouTubeTVKiosk`. Pass `-DataRoot "C:\path\to\folder"` to keep it somewhere else, as HTPC Suite does to keep the kiosk inside its own folder.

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
| `YTKIOSK_FALLBACK_DAYS` | `-FallbackDays` | 1 | How many days a video remembers its lower fallback quality. 0 remembers it for good. See [Quality fallbacks](#quality-fallbacks). |
| `YTKIOSK_USER_AGENT` | `-UserAgent` | `ps4` | Which TV device the kiosk presents itself as: `ps4`, `cobalt27`, `ps4firefox`, `wiiu`, `tizen`, or a full user agent of your own. Change it rarely. See [User agent](#user-agent). |
| `YTKIOSK_SPONSORBLOCK_CATEGORIES` | `-SponsorBlockCategories` | `sponsor` | Which SponsorBlock segments to skip, as a comma separated list with no spaces. See [SponsorBlock categories](#sponsorblock-categories). |

A video that stalls for 10 seconds or errors is always retried once and then falls back, whatever these are set to.

Several settings go in one launch option line, separated by spaces:

* Linux: `YTKIOSK_MAX_QUALITY=1080 YTKIOSK_SPONSORBLOCK_CATEGORIES=sponsor,selfpromo %command%`
* Windows: `-MaxQuality 1080 -SponsorBlockCategories sponsor,selfpromo`

A Linux value that isn't valid is ignored with a warning and the default is used. On Windows the launcher shows an error naming the bad setting and does not start.

### Quality fallbacks

The kiosk asks the player for a range from the best quality down to the lowest fallback, so the player can still switch down by itself when a stream struggles instead of being locked to one quality.

When a video errors or stalls, the kiosk first reloads it once at the same quality, since a failure at startup is often temporary on YouTube's side. Decode errors and unsupported formats skip the retry. The player's own errors (like "Something went wrong") are caught and logged with YouTube's error code, not only errors from the video itself.

When a video still fails, falls behind on buffering or drops too many frames, it falls back to a lower quality and the kiosk saves that choice for the video, so it starts at the lower quality next time instead of failing again. Each video can fall back at most two steps.

By default a saved fallback lasts a day, because a video that fails at first usually plays fine at full quality later. If your connection or machine is always the cause, keep fallbacks longer or for good.

* `YTKIOSK_FALLBACK_DAYS=7 %command%` (Linux) or `-FallbackDays 7` (Windows) retries full quality after a week.
* Use whole days from 0 to 3650. 0 means never expire.
* Fallbacks saved before this setting existed count as saved on the first launch that uses it.

On a livestream, a fallback reloads the stream at the live edge instead of where you were.

### Attestation rejections

Sometimes YouTube's anti bot check rejects the playback session itself. The video stops about a minute in with "Something went wrong" and the error code `ump.spsrejectfailure`. A lower quality can't fix that, so for this error the kiosk:

* reloads the whole page on the same video for a fresh session and seeks back to where it stopped (livestreams resume at the live edge)
* undoes a quality fallback that a stall saved in the two minutes before the error, since the stall was the rejection
* does this at most once per video per launch, so a rejection that lasts can't loop

The kiosk also logs whether each video's stream links carry `pcm2=yes`. [Morphe](https://github.com/MorpheApp/morphe-patches) found that YouTube puts some visitor ids (a browser cookie separate from your sign in) in an A/B test marked this way, and those streams stop after about a minute. When a rejected video had `pcm2=yes`, the kiosk first replaces the visitor id (it clears the visitor cookies and the copy the TV app stores), keeping you signed in. That happens at most once per launch.

The log also records YouTube's attestation calls (`botguard`, `att-get` and `atr`) with their HTTP status, where 0 means the call failed or was blocked.

### User agent

YouTube only serves its TV interface to TV and console browsers, and decides a lot from the user agent (which player it loads, the qualities it offers, thumbnail sizes). The kiosk presents itself as one of these presets:

| Preset | Presents itself as | Notes |
|---|---|---|
| `ps4` (default) | a PS4 running Cobalt 19 | Tested on the original laptop with full 4K60. Sends no client hints, like a real PS4. |
| `cobalt27` | a desktop Cobalt 27 build named YouTubeTVKiosk, the format VacuumTube uses | Gets the newer TV interface that current consoles get. Less tested here. Sends Cobalt 27 client hints (brand YouTubeTVKiosk, platform Starboard). |
| `ps4firefox` | a PS4 running the older Firefox based Leanback Shell | Morphe's main TV client (`TV_SABR`). Untested here. |
| `wiiu` | a Nintendo Wii U browser | Morphe's fallback TV client (`TV_SABR_WII_U`). Untested here. The Wii U is an old 1080p device, so expect a limited quality ladder. |
| `tizen` | an older Samsung smart TV on Tizen 2.4 | Morphe's live stream client (`TV_DASH`). Not recommended: this device class caps 60fps video at 720p, which is the quality cap this kiosk originally had. |

The `ps4firefox`, `wiiu` and `tizen` user agents are copied from [Morphe](https://github.com/MorpheApp/morphe-patches) (`ClientType.java`, as of November 2026). Morphe's other presets (Android, Android VR and XR, Creator, Music, visionOS) spoof YouTube's app clients from inside a native app, which a browser on `youtube.com/tv` can't do, so they aren't offered here. None of these three browsers sends client hints, so the kiosk sends none with them either.

You can also pass a full user agent of your own:

* Linux: `YTKIOSK_USER_AGENT="Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; my-kiosk/1.0" %command%`
* Windows: `-UserAgent 'Mozilla/5.0 (PS4; Leanback Shell) Cobalt/19.lts.0-qa; compatible; my-kiosk/1.0'`

A custom user agent must start with `Mozilla/` (Windows also rejects double quotes in it). If it doesn't look like a TV or console (no `Cobalt/`, `Leanback Shell`, `SMART-TV` or `Nintendo` in it), the launcher warns that YouTube may not serve the TV interface. The client hints always follow whatever user agent is used (see [Notes](#notes)).

**Switch rarely.** Each change makes your Google account look like a new TV device. Switching back and forth in a short time (for example while testing presets) has made TV playback fail with "Something went wrong" across the whole account for a while, even though regular youtube.com kept working. Pick one, test it once, and stay on it. If TV playback breaks right after switching, go back to your previous setting and give it time instead of switching again.

### SponsorBlock categories

Pick any of these, comma separated with no spaces:

| Category | Skips |
|---|---|
| `sponsor` | Paid promotions |
| `selfpromo` | Unpaid self promotion, merch, and shout outs |
| `interaction` | Reminders to like, subscribe or follow |
| `intro` | Intro animations and intermissions |
| `outro` | End cards and credits |
| `preview` | Recaps and previews of other parts of the video |
| `hook` | Opening teasers and hooks |
| `filler` | Tangents and jokes that aren't needed for the main content |
| `music_offtopic` | Non music parts of music videos |

For example, `YTKIOSK_SPONSORBLOCK_CATEGORIES=sponsor,selfpromo,interaction %command%` on Linux, or `-SponsorBlockCategories sponsor,selfpromo,interaction` on Windows.

## Development

Run `npm install` once. A pre-commit hook then runs `npm test` (syntax checks and simulation tests of `inject.js`) and blocks `.env` files.

To release, push to main, write the changes into a notes file and run `python tools/release.py v1.7 --notes notes.md` (add `--dry-run` to only build). It needs git, npm and a logged in `gh`, and runs on Windows so it can build the launcher exe. It checks that main is pushed and clean, runs the tests, builds both zips (uBlock Origin comes from `ublock-origin/` or else from the last release), adds the uBlock Origin version and SHA256 lines to the notes, publishes, and checks the uploaded zips against the build.

## Notes

* Keep the user agent stable (see [User agent](#user-agent)). Switching TV identities on one Google account can get playback throttled.
* Brave sends empty client hints under a custom user agent. `shared/client-hints.js` derives them from the user agent instead: none for Cobalt before 27 (like a real PS4), and the device brand with the Starboard platform for Cobalt 27 and later. It covers request headers and `navigator.userAgentData` in the page, but not inside web workers. With a Cobalt 27 user agent the very first page load can go out without hints before the extension sets them.
* Personal project. Ad blocking and user agent spoofing may conflict with YouTube's Terms of Service, so use at your own discretion. uBlock Origin is GPLv3 and ships with its license. SponsorBlock data comes from its public API.

## Troubleshooting log

The kiosk logs ads, skips, codecs, errors and fallbacks to its Brave profile (localStorage under `ytkiosk-adlog`). Each platform has a reader that prints the newest entries with local times. It works whether or not the kiosk is running, and it only reads the profile.

* Linux: run `youtube-tv-adlog` (needs Python 3). `-n 100` shows the last 100 entries (`-n 0` shows all), `--json` prints the raw entries, and `--profile DIR` reads a different profile folder.
* Windows: run `youtube-tv-adlog.cmd` from the extracted zip. `-Count 100` shows the last 100 entries (`-Count 0` shows all), `-Json` prints the raw entries, `-DataRoot DIR` reads the profile of a kiosk started with that `-DataRoot`, and `-ProfileDir DIR` reads any other profile folder.

Brave writes the log a few seconds after each event, so the very last entry can lag slightly.

---

<sub>this code was made using ai assistance</sub>
