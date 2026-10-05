# YouTube TV Kiosk

A controller friendly YouTube TV (`youtube.com/tv`) kiosk for a living room PC or laptop, launched from Steam Big Picture. It runs Brave in kiosk mode with a small extension (built from `shared/inject.js` on every launch) that:

* forces the highest available playback quality, dropping a video to 1080p and then 720p if it errors or stalls, and remembering that per video
* blocks AV1 so 4K plays as VP9 on GPUs without AV1 decode
* skips sponsor segments using SponsorBlock (looked up by hash prefix, so the full video ID is never sent)
* mutes and skips ads that uBlock Origin can't strip on the TV interface (stitched ads), then rewinds any overshoot to where the video left off
* logs ads, codecs, playback errors and quality fallbacks to the page's localStorage under `ytkiosk-adlog`
* hides the Shorts shelf, dismisses "Are you still watching?", and hides an idle mouse cursor

Both versions identify as a PS4 (Cobalt) client. That is what makes `youtube.com/tv` serve its TV interface with full 4K60 playback.

## Releases

Each release has a separate zip for each platform. Each zip is ready to use and includes uBlock Origin, which is not committed to this repo.

| Platform | Folder | Release zip |
|---|---|---|
| Linux (Bazzite / Fedora Atomic, KDE Plasma on Wayland) | [`linux/`](linux/) | `youtube-tv-kiosk-linux.zip` |
| Windows 10 / 11 | [`windows/`](windows/) | `youtube-tv-kiosk-windows.zip` |

## Linux setup

Requires the Brave flatpak (`com.brave.Browser`) and the AntiMicroX flatpak (`io.github.antimicrox.antimicrox`). `wmctrl` is optional: when installed, it moves keyboard focus to the kiosk window on launch.

1. Copy `youtube-tv-kiosk.sh` and `inject.js` to `~/.local/bin/`, and make the script executable. The script reads `inject.js` from its own folder on every launch.
2. Copy `youtube-tv.gamecontroller.amgp` to your home folder.
3. Copy the release's `ublock-origin` folder to `~/.var/app/com.brave.Browser/data/ublock-origin`.
4. Add the script to Steam as a non Steam game, and set Steam Input to "Forced Off" for it. AntiMicroX handles the controller, because Steam Input's keyboard emulation doesn't work under KWin on Wayland.

## Windows setup

Requires Brave. Steam Input works on Windows, so AntiMicroX is optional.

1. Extract the release zip anywhere.
2. In Steam, choose Add a Non Steam Game and select `youtube-tv-kiosk.exe`. (Steam's picker only accepts `.exe` files, which is why the launcher exists.)
3. Give it a Steam Input layout that maps the controller to the arrow keys, Enter and Escape (see Exiting below).
4. Optional: to use AntiMicroX instead, add `-AntiMicroX "C:\path\to\antimicrox.exe"` to the shortcut's launch options and set Steam Input to "Forced Off".

`youtube-tv-kiosk.exe` is a small launcher that runs `youtube-tv-kiosk.ps1` with no console window, passes launch options through, and stays running until the kiosk closes, so Steam's Stop button closes Brave too. Its source and build script are in `launcher/`. To rebuild it, run `launcher\build-launcher.cmd` (it uses the C# compiler included with Windows). `youtube-tv-kiosk.cmd` still works for launching from Explorer or a shortcut.

The browser profile and generated extension are kept in `%LOCALAPPDATA%\YouTubeTVKiosk`. The launcher bypasses the PowerShell execution policy for this one script only. On a work managed PC, check that this is allowed first. The launcher is unsigned, so Windows SmartScreen or antivirus software may warn about it the first time.

## Exiting

Works the same on Linux and Windows. Open the exit menu with the keyboard (hold **Escape + Enter** together) or the controller (hold **L3 + R3**, both sticks pressed in, for one second). It asks "Exit YouTube?" with Cancel selected first:

* Arrow keys or the d-pad choose, **Enter** or **A** confirms, **Escape** or **B** cancels.
* Choosing Exit closes the kiosk and returns to Steam.

When the controller's A and B buttons send Enter and Escape (as with the bundled AntiMicroX profile), holding **A + B** sends the keyboard chord too. The L3 + R3 combo is read directly from the gamepad, so it works whenever Brave can see the controller itself, as with Steam Input set to "Forced Off" (the AntiMicroX setup, required on Linux).

## Development

Run `npm install` once after cloning. It installs a Husky pre-commit hook that blocks `.env` files and runs `npm test`: syntax checks for every launcher and generated extension file, plus simulation tests of the page script (exit menu, AV1 block, ad muting and rewind, quality fallback) in a fake browser. The PowerShell and shellcheck checks run only when `pwsh` or `shellcheck` is installed. None of this ships in the release zips.

## Notes

* **AV1:** the extension reports AV1 as unsupported, because the original laptop's GPU (AMD Renoir) has no AV1 hardware decode. On a GPU that has it, that block in the extension can be removed.
* **Keep the user agent stable.** Switching the spoofed TV identity back and forth on one Google account can get TV playback throttled account wide.
* **Terms and licenses:** this is a personal project. Ad blocking and user agent spoofing may conflict with YouTube's Terms of Service, so use it at your own discretion. uBlock Origin is GPLv3 licensed and ships with its own `LICENSE.txt`. SponsorBlock data comes from the public SponsorBlock API.
