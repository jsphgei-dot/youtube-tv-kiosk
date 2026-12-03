# The kiosk's checks in the suite's clean PC test. Each function gets the test script as e
import os
from pathlib import Path

os.environ.setdefault("KIOSK_ZIP", "/plugin-release.zip")
KEY = "youtube-tv-kiosk"
EXPECTED = {KEY: True}
NAMES = {KEY: "YouTube TV kiosk"}
SRC = Path("/plugin-repo")
HOME = Path.home()
KIOSK = HOME / ".local/bin/youtube-tv-kiosk.sh"
DEV_KIOSK = HOME / "dev/youtube-tv-kiosk.sh"
UBLOCK = HOME / ".var/app/com.brave.Browser/data/ublock-origin"


def script():
    return (SRC / "linux/youtube-tv-kiosk.sh").read_bytes()


def state(e, key):
    return os.path.lexists(KIOSK)


def before_install(e):
    e.write(DEV_KIOSK, "# dev checkout\n")
    KIOSK.parent.mkdir(parents=True, exist_ok=True)
    KIOSK.symlink_to(DEV_KIOSK)


def installed(e):
    staged = e.SHARE / "files" / KEY
    e.check((staged / "youtube-tv-kiosk.sh").read_bytes() == script(), "kiosk staged from its plugin folder")
    e.check((staged / "inject.js").read_bytes() == (SRC / "shared/inject.js").read_bytes(), "kiosk page script staged")
    e.check(
        (e.SHARE / "plugins/kiosk_plugin.py").read_bytes() == (SRC / "plugin/kiosk_plugin.py").read_bytes(),
        "kiosk plugin installed from its repo",
    )
    e.check((staged / "youtube-tv-adlog").exists(), "kiosk log reader staged")
    e.check((staged / "ublock-origin/manifest.json").exists(), "uBlock Origin downloaded from the kiosk release")


def left_alone(e):
    e.check(KIOSK.is_symlink() and DEV_KIOSK.read_text() == "# dev checkout\n", "existing kiosk symlink left alone")


def window(e, click):
    click(KEY, False)
    e.check(Path(f"{KIOSK}{e.BAK}").is_symlink(), "kiosk symlink kept as a backup")
    click(KEY, True)
    e.check(not KIOSK.is_symlink() and KIOSK.read_bytes() == script(), "kiosk launcher placed")
    e.check(
        os.access(KIOSK, os.X_OK) and (HOME / ".local/bin/inject.js").exists(), "kiosk launcher executable with its page script"
    )
    e.check((UBLOCK / "manifest.json").exists(), "uBlock Origin placed for Brave")
    e.check((HOME / "youtube-tv.gamecontroller.amgp").exists(), "kiosk controller profile placed")
    e.check(DEV_KIOSK.read_text() == "# dev checkout\n", "the symlinked dev checkout was never written through")
    e.check(
        e.flatpak_installed("com.brave.Browser") and e.flatpak_installed("io.github.antimicrox.antimicrox"),
        "switching the kiosk on installs Brave and AntiMicroX",
    )


def tampered(e):
    return [KIOSK]


def updated(e):
    e.check(KIOSK.read_bytes() == script(), "update refreshes the switched on kiosk")


def uninstalled(e):
    e.check(KIOSK.is_symlink() and KIOSK.resolve() == DEV_KIOSK, "kiosk symlink to the dev checkout restored")
    e.check(DEV_KIOSK.read_text() == "# dev checkout\n", "dev checkout untouched")
    e.check(not UBLOCK.exists(), "uBlock Origin copy removed")
