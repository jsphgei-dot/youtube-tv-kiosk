# The YouTube TV kiosk as an HTPC Suite add-on. The suite loads this file and calls register with its suite_core
import json
import os
import shutil
import time
from pathlib import Path

import add_ons
import restart
from suite_common import LOCALAPPDATA, PROGRAM_DATA, PROGRAMS

KEY = "youtube-tv-kiosk"
REPO = "jsphgei-dot/youtube-tv-kiosk"
# The suite module the functions here work with, set by register
core = None

# The Windows kiosk, its data in the suite's folder, and where older suites and the kiosk itself kept them
KIOSK_DIR = PROGRAMS / KEY
KIOSK_DATA = PROGRAM_DATA / KEY
KIOSK_OLD_DIR = LOCALAPPDATA / "Programs/youtube-tv-kiosk"
KIOSK_OLD_DATA = LOCALAPPDATA / "YouTubeTVKiosk"
# AntiMicroX keeps its command line settings in the registry even when portable, under a company name it never sets,
# so the key is shared with any AntiMicroX the owner runs. Whether it was there before the suite's copy is noted once
ANTIMICROX_KEY = r"Software\Unknown Organization\antimicrox"


# The launch option that keeps the kiosk's data in the suite's folder. Only once the kiosk takes -DataRoot (kiosk v1.10
# and later), since an older one stops at an option it doesn't know, and only once the data has moved there, since
# the kiosk would otherwise start with an empty profile and lose the YouTube login
def data_option():
    try:
        takes_it = "$DataRoot" in (KIOSK_DIR / "youtube-tv-kiosk.ps1").read_text(encoding="utf-8-sig")
    except OSError:
        return ""
    return f'-DataRoot "{KIOSK_DATA}" ' if takes_it and (KIOSK_DATA.exists() or not KIOSK_OLD_DATA.exists()) else ""


def kiosk_target():
    if core.WINDOWS:
        return restart.Target("YouTube TV kiosk", exes=("youtube-tv-kiosk.exe",))
    return restart.Target("YouTube TV kiosk", script=str(restart.LAUNCHERS / "youtube-tv-kiosk.sh"))


def component():
    return core.Component(
        KEY,
        "YouTube TV kiosk",
        "Lets the Steam shortcut open youtube.com/tv in Brave's kiosk mode",
        "System",
        core.Spec(
            "user-files",
            files=(
                ("youtube-tv-kiosk.sh", ".local/bin/youtube-tv-kiosk.sh", 0o755),
                ("youtube-tv-adlog", ".local/bin/youtube-tv-adlog", 0o755),
                ("inject.js", ".local/bin/inject.js", 0o644),
                ("sponsorblock-bridge.js", ".local/bin/sponsorblock-bridge.js", 0o644),
                ("sponsorblock-background.js", ".local/bin/sponsorblock-background.js", 0o644),
                ("client-hints.js", ".local/bin/client-hints.js", 0o644),
                ("client-hints-rules.json", ".local/bin/client-hints-rules.json", 0o644),
                ("youtube-tv.gamecontroller.amgp", "youtube-tv.gamecontroller.amgp", 0o644),
                ("ublock-origin", ".var/app/com.brave.Browser/data/ublock-origin", 0o755),
                ("youtube-tv-kiosk.desktop", ".local/share/applications/youtube-tv-kiosk.desktop", 0o644),
            ),
        ),
        core.Spec("kiosk", files=((KEY, "{share}/programs/youtube-tv-kiosk", 0o755),)),
        note="Needs Brave and AntiMicroX"
        + (", with Steam Input set to Forced Off for the shortcut" if core.WINDOWS else " in the suite's own Flatpak installation"),
        needs=("Brave.Brave", "AntiMicroX.antimicrox") if core.WINDOWS else ("com.brave.Browser", "io.github.antimicrox.antimicrox"),
        restarts=kiosk_target(),
    )


# The suite's own portable copies of the programs the Windows kiosk needs
def own_needs():
    return {
        "AntiMicroX.antimicrox": core.Component(
            "antimicrox",
            "AntiMicroX",
            "Maps the controller to keys for the YouTube TV kiosk",
            "Needs",
            # The portable build always keeps its settings in an ini next to its exe
            windows=core.own_copy(
                "antimicrox",
                "AntiMicroX/antimicrox",
                r"antimicrox-[\w.]+-PortableWindows-AMD64\.zip",
                (),
                exe="bin/antimicrox.exe",
                keep=("bin/antimicrox_settings.ini",),
            ),
        ),
        # Brave's own zip build runs without installing and brings no updater. The kiosk gives it its own profile
        # folder, so it never shares anything with the owner's Brave
        "Brave.Brave": core.Component(
            "brave",
            "Brave",
            "Runs the YouTube TV kiosk",
            "Needs",
            windows=core.own_copy("brave", "brave/brave-browser", r"brave-v[\d.]+-win32-x64\.zip", (), exe="brave.exe", checksum=True),
        ),
    }


def fix_antimicrox(folder):
    if not core.WINDOWS:
        return
    ledger = core.read_json(core.LEDGER)
    before = ledger.setdefault("registry-before", {})
    if ANTIMICROX_KEY not in before:
        company = ANTIMICROX_KEY.rsplit("\\", 1)[0]
        before[ANTIMICROX_KEY] = core.Registry.exists(ANTIMICROX_KEY)
        before[company] = core.Registry.exists(company)
        core.write_json(core.LEDGER, ledger)


# Takes the key back out when the suite's copy made it, and its parent once nothing else is in it
def clean_antimicrox():
    if not core.WINDOWS:
        return
    import winreg

    before = core.read_json(core.LEDGER).get("registry-before", {})
    for path in (ANTIMICROX_KEY, ANTIMICROX_KEY.rsplit("\\", 1)[0]):
        if before.get(path, True):
            continue
        try:
            winreg.DeleteKey(winreg.HKEY_CURRENT_USER, path)
        except OSError:
            # Missing, or it holds something now, in which case it stays
            pass


# The Windows kiosk also gets a Start menu shortcut that hands it AntiMicroX the way its Steam shortcut does
def windows_kind():
    class Kiosk(core.UserFiles):
        launcher_names_programs = True

        @classmethod
        def enable(cls, c, params):
            super().enable(c, params)
            cls.add_launcher(c)

        @staticmethod
        def launcher(c):
            return core.start_menu(c.name)

        # The kiosk runs the suite's own Brave and AntiMicroX, which find_exe prefers over any the owner has
        @staticmethod
        def add_launcher(c):
            import steam_games

            # An update in this same process may just have installed the suite's own copies
            steam_games.find_exe.cache_clear()
            args = [data_option().strip()] if data_option() else []
            for flag, exe in (("-BravePath", "brave.exe"), ("-AntiMicroX", "antimicrox.exe")):
                found = steam_games.find_exe(exe)
                if found:
                    args.append(f'{flag} "{found}"')
            core.add_to_start_menu(c.name, core.dest_path(c.spec.files[0][1]) / "youtube-tv-kiosk.exe", " ".join(args))

        @classmethod
        def disable(cls, c):
            core.start_menu(c.name).unlink(missing_ok=True)
            super().disable(c)

    return Kiosk


# The GitHub token Git keeps for github.com, read without ever asking for a sign in
def git_github_token():
    exe = core.which("git")
    if not exe:
        return ""
    out = core.run([exe, "credential", "fill"], input="protocol=https\nhost=github.com\n\n", env=dict(os.environ, **core.GIT_QUIET))
    if out.returncode:
        return ""
    return next((l.removeprefix("password=") for l in out.stdout.splitlines() if l.startswith("password=")), "")


def latest_release():
    gh = core.which("gh")
    if gh:
        out = core.run([gh, "release", "view", "--repo", REPO, "--json", "tagName", "--jq", ".tagName"])
        if out.returncode == 0 and out.stdout.strip():
            return out.stdout.strip()
    token = git_github_token()
    headers = {"Authorization": f"Bearer {token}"} if token else None
    try:
        return core.fetch_json(f"https://api.github.com/repos/{REPO}/releases/latest", 10, headers)["tag_name"]
    except (OSError, ValueError, KeyError):
        raise core.SuiteError("couldn't reach the YouTube TV kiosk releases, so sign in to GitHub in Git or with gh auth login and try again")


class KioskAddOn(add_ons.AddOn):
    key = KEY
    name = "YouTube TV kiosk"
    parts = (KEY,)
    # The kiosk keeps its own error log
    error_log = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / KEY / "errors.jsonl"
    error_title = "YouTube TV couldn't start"
    error_steps = (
        "In the HTPC Suite tray app, press Update now or turn the YouTube TV kiosk off and on again.",
        "Then start YouTube TV again.",
    )

    def register(self, suite):
        global core
        core = suite
        restart.WINDOWS_LAUNCHERS["youtube-tv-kiosk.exe"] = "brave.exe"
        restart.WINDOWS_EXES.update({"Brave.Brave": ("brave.exe",), "AntiMicroX.antimicrox": ("antimicrox.exe",)})
        restart.NAMES.update(
            {
                "com.brave.Browser": "Brave",
                "Brave.Brave": "Brave",
                "io.github.antimicrox.antimicrox": "AntiMicroX",
                "AntiMicroX.antimicrox": "AntiMicroX",
            }
        )
        if core.WINDOWS:
            core.OWN_NEEDS.update(own_needs())
            core.PORTABLE_FIXES["antimicrox"] = fix_antimicrox
            core.PORTABLE_CLEANUPS["antimicrox"] = clean_antimicrox
        core.add_part(component(), windows_kind() if core.WINDOWS else None)

    # The installer notes where the kiosk files came from, a git checkout and its commit or a release tag
    def source(self):
        try:
            return json.loads((core.SHARE / "kiosk-source.json").read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    def repo(self):
        return self.source().get("repo") or ""

    def behind(self):
        src = self.source()
        if src.get("repo") and src.get("commit"):
            count = core.commits_behind(src)
            return f"{count} new change{'s' if count != 1 else ''}" if count else ""
        if src.get("release"):
            latest = latest_release()
            return latest if latest != src["release"] else ""
        return ""

    # Moves the kiosk an older suite put in %LOCALAPPDATA%\Programs, and the data the kiosk kept in
    # %LOCALAPPDATA%\YouTubeTVKiosk, into the suite's own folders. Each is one rename on the same drive, which Windows
    # refuses while the kiosk runs, so nothing is half moved and it tries again on the next refresh
    def before_refresh(self):
        if not core.WINDOWS:
            return False
        moved = False
        owned = core._owned()
        if str(KIOSK_OLD_DIR) in owned and KIOSK_OLD_DIR.is_dir() and not os.path.lexists(KIOSK_DIR):
            try:
                KIOSK_DIR.parent.mkdir(parents=True, exist_ok=True)
                KIOSK_OLD_DIR.rename(KIOSK_DIR)
            except OSError:
                return False
            owned.discard(str(KIOSK_OLD_DIR))
            owned.add(str(KIOSK_DIR))
            core._save_owned(owned)
            moved = True
        # The data moves only once the kiosk there can be told where it is, and only data the suite's kiosk made. A
        # kiosk the owner ran before the suite keeps its data, and the suite's kiosk starts from a copy of it
        if KIOSK_OLD_DATA.is_dir() and not KIOSK_DATA.exists() and "$DataRoot" in core._read_text(KIOSK_DIR / "youtube-tv-kiosk.ps1"):
            KIOSK_DATA.parent.mkdir(parents=True, exist_ok=True)
            try:
                if core.existed_before(core.BY_KEY[KEY]):
                    shutil.copytree(KIOSK_OLD_DATA, KIOSK_DATA)
                else:
                    KIOSK_OLD_DATA.rename(KIOSK_DATA)
                moved = True
            except OSError:
                # A copy that stopped halfway goes again, so the kiosk keeps its old data until a whole copy is there
                shutil.rmtree(KIOSK_DATA, ignore_errors=True)
        return moved

    def template_values(self):
        return {"kiosk_data": data_option()} if core.WINDOWS else {}

    def paths(self):
        repo = self.repo()
        rows = [
            (self.name, "Kiosk files", KIOSK_DIR if core.WINDOWS else core.HOME / ".local/bin/youtube-tv-kiosk.sh"),
            (self.name, "Kiosk git checkout", Path(repo) if repo else None),
        ]
        if core.WINDOWS:
            return rows
        return rows + [
            (self.name, "Controller profile", core.HOME / "youtube-tv.gamecontroller.amgp"),
            ("Errors", "YouTube TV kiosk error log", self.error_log),
        ]

    def probes(self, check, need):
        @check("INS-09", KEY)
        def kiosk_has_brave_and_antimicrox():
            missing = core.missing_needs(core.BY_KEY[KEY])
            need(not missing, f"missing {', '.join(missing)}")

        if not core.WINDOWS:

            @check("KSK-05", KEY)
            def kiosk_logged_no_errors_today():
                if not self.error_log.exists() or time.time() - self.error_log.stat().st_mtime > 86400:
                    return "no errors today"
                lines = self.error_log.read_text(encoding="utf-8", errors="replace").splitlines()
                raise AssertionError(f"{len(lines)} kiosk errors logged, last: {lines[-1][:160]}")


ADD_ON = KioskAddOn()
