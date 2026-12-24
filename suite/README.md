# HTPC Suite add-on

This folder makes the kiosk a part of HTPC Suite. The suite's own repo doesn't mention it.

Clone this repo to a folder you keep, then run the add-on's installer from it. HTPC Suite has to be installed first.

* **Linux:** `suite/install.sh`. Updates then follow the checkout.
* **Windows:** `powershell -ExecutionPolicy Bypass -File suite\install.ps1`. Updates then follow this repo's releases.

**A PC that had the kiosk before add-ons** needs this once too, after its suite update. The suite's public builds don't mention the kiosk, so an update can't add it. Running the installer brings the part back, and keeps the kiosk's files, Steam shortcut, login and on or off choice.

* `add_on.py`: the part, the programs it needs, update checks and health checks.
* `stage.sh`, `stage.ps1`: run by the suite's installer to bring in the kiosk's files.
* `steam-games.toml`, `steam-layouts/`: its Steam shortcut and controller layout.
* `KIOSK_ZIP`: set it to a release zip to install from that file.

Test it with `HTPC_REPO=<suite checkout> python3 tests/test_add_on.py`.

## Notes moved from the suite's docs

Every connected controller drives the kiosk, not just the first. AntiMicroX only gives its profile to the pads connected when it starts, so the launch script watches for new pads. A pad switched on after the kiosk opens works about 4 seconds later: on Windows the script sends the profile to AntiMicroX again, and on Linux it restarts AntiMicroX.

### L3 + R3 closes the YouTube kiosk instantly, without its exit menu

L3 + R3 is the one combo on every controller layout (Xbox, Nintendo, PlayStation), so it's the universal "get me out" button, at two levels:

1. **`l3r3-quit` is the primary defense.** It's always on and instant, and closes whatever is focused, so nothing (a stray popup, a frozen app) can strand you at the couch. On this laptop it closes the kiosk the moment both sticks go down.
2. **The kiosk has its own L3 + R3 exit menu,** so a standalone install (Windows, or a machine without `l3r3-quit`) exits with the same combo. On this laptop the helper acts first, so that menu doesn't appear, which is intended.

Don't change either side to separate them.

### YouTube TV kiosk

* **Keep the spoofed device identity stable.** Switching the TV user agent back and forth on one Google account in a short time got TV playback throttled account wide.
* **Never attach a debug port or devtools** to the kiosk browser. It can get the client refused by YouTube. The kiosk logs diagnostics to localStorage instead (key `ytkiosk-adlog`).
* **Don't `flatpak kill` shared apps** while testing. Stopping an app by Flatpak ID once killed the live kiosk; stop only the process you started.

The Windows release, unpacked to `%LOCALAPPDATA%\htpc-suite\programs\youtube-tv-kiosk`, with its data (its Brave profile with the YouTube login) in `htpc-suite\program-data\youtube-tv-kiosk`, passed to it as `-DataRoot` once the installed kiosk takes that option (kiosk v1.10). A kiosk an older suite put in `%LOCALAPPDATA%\Programs` and its data in `%LOCALAPPDATA%\YouTubeTVKiosk` move there in one rename each on the next refresh, which waits while the kiosk runs. A kiosk you ran before the suite keeps its data, and the suite's copy starts from a copy of it. It runs the suite's own Brave (the official `brave-v*-win32-x64.zip`, checked against its published sha256, in `htpc-suite\programs\brave`) and AntiMicroX (`htpc-suite\programs\antimicrox`), which come and go with the kiosk. A Brave or AntiMicroX installed through winget is never upgraded or removed, since the suite never recorded whether it installed them. AntiMicroX keeps a small key at `HKCU\Software\Unknown Organization\antimicrox` even when portable, which the suite removes when switched off if its copy made it.

The YouTube TV kiosk uses AntiMicroX on Windows too, since its Steam Input layout (`youtube-tv-kiosk`) didn't reach the kiosk when tried. The suite's kiosk shortcut gets `-BravePath "<path to brave.exe>" -AntiMicroX "<path to antimicrox.exe>"` pointing at the suite's own copies as its launch options, and the kiosk starts AntiMicroX with its profile (D-pad for the arrow keys, A for Enter, B for Escape, X for Volume Down, Y for Volume Up) and stops it on exit. Without AntiMicroX the shortcut has no launch options. Set Steam Input to Forced Off for the shortcut once (in Big Picture, the shortcut's Controller settings), or Steam keeps the controller to itself.
