# The YouTube TV kiosk as a plugin. The suite knows only the plugin interface, so a build without this file has no kiosk
import json
import os
import shutil
from pathlib import Path

import restart
from suite_common import HOME, LOCALAPPDATA, PROGRAM_DATA, PROGRAMS, SHARE, WINDOWS

KEY = "youtube-tv-kiosk"
NAME = "YouTube TV kiosk"
REPO = "jsphgei-dot/youtube-tv-kiosk"
# The Windows kiosk, its data in the suite's folder, and where older suites and the kiosk itself kept them
KIOSK_DIR = PROGRAMS / KEY
KIOSK_DATA = PROGRAM_DATA / KEY
KIOSK_OLD_DIR = LOCALAPPDATA / "Programs/youtube-tv-kiosk"
KIOSK_OLD_DATA = LOCALAPPDATA / "YouTubeTVKiosk"
# The installers note where the kiosk files came from, a git checkout and its commit or a release tag
KIOSK_SOURCE = SHARE / "kiosk-source.json"
# The kiosk keeps its own error log and the tray shows each new error as a banner
KIOSK_ERRORS = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local" / "state") / KEY / "errors.jsonl"
KIOSK_STEPS = [
    "In the HTPC Suite tray app, press Update now or switch the YouTube TV kiosk off and on again.",
    "Then start YouTube TV again.",
]
STEAM_APPS = [
    {
        "title": KEY,
        "appid": 2499359185,
        "linux": {
            "exe": '"{home}/.local/bin/youtube-tv-kiosk.sh"',
            "start": "{home}/.local/bin/",
            "options": "--flatpak-installation htpc-suite",
        },
        "windows": {
            "exe": '"{localappdata}/htpc-suite/programs/youtube-tv-kiosk/youtube-tv-kiosk.exe"',
            "options": '{kiosk_data}-BravePath "{exe?:brave.exe}" -AntiMicroX "{exe?:antimicrox.exe}"',
            # AntiMicroX only sees the controller while Steam Input leaves it alone
            "steam_input": "0",
        },
        "sgdb": 5329929,
    }
]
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


# The launch option that keeps the kiosk's data in the suite's folder. Only once the kiosk takes -DataRoot, since an older
# one stops at an option it doesn't know, and only once the data has moved there, since the kiosk would otherwise start
# with an empty profile and lose the YouTube login
def kiosk_data_option():
    try:
        takes_it = "$DataRoot" in (KIOSK_DIR / "youtube-tv-kiosk.ps1").read_text(encoding="utf-8-sig")
    except OSError:
        return ""
    return f'-DataRoot "{KIOSK_DATA}" ' if takes_it and (KIOSK_DATA.exists() or not KIOSK_OLD_DATA.exists()) else ""


def template_values():
    return {"kiosk_data": kiosk_data_option()} if WINDOWS else {}


def kiosk_target():
    if restart.WINDOWS:
        return restart.Target(NAME, exes=("youtube-tv-kiosk.exe",))
    return restart.Target(NAME, script=str(restart.LAUNCHERS / "youtube-tv-kiosk.sh"))


# AntiMicroX keeps its command line settings in the registry even when portable, under a company name it never sets,
# so the key is shared with any AntiMicroX the owner runs. Whether it was there before the suite's copy is noted once
ANTIMICROX_KEY = r"Software\Unknown Organization\antimicrox"


def _registry_key_exists(path):
    import winreg

    try:
        winreg.CloseKey(winreg.OpenKey(winreg.HKEY_CURRENT_USER, path))
        return True
    except OSError:
        return False


def events_start():
    import steam_input_check

    return steam_input_check.events_end(KIOSK_ERRORS)


# New kiosk errors as tray events with the suite's steps for fixing the kiosk
def kiosk_events(pos):
    import steam_input_check

    errors, pos = steam_input_check.read_events(pos, KIOSK_ERRORS)
    return [
        {
            "time": e.get("time"),
            "session": None,
            "title": e.get("title", "YouTube TV couldn't start"),
            "detail": e.get("detail", ""),
            "steps": KIOSK_STEPS,
        }
        for e in errors
    ], pos


def register(core):
    core.KIOSK_DIR, core.KIOSK_DATA, core.KIOSK_OLD_DIR, core.KIOSK_OLD_DATA = (
        KIOSK_DIR,
        KIOSK_DATA,
        KIOSK_OLD_DIR,
        KIOSK_OLD_DATA,
    )
    core.KIOSK_SOURCE, core.kiosk_data_option = KIOSK_SOURCE, kiosk_data_option

    def kiosk_source():
        try:
            return json.loads(core.KIOSK_SOURCE.read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    # The GitHub token Git keeps for github.com, read without ever asking for a sign in
    def git_github_token():
        exe = core.which("git")
        if not exe:
            return ""
        out = core.run([exe, "credential", "fill"], input="protocol=https\nhost=github.com\n\n", env=dict(os.environ, **core.GIT_QUIET))
        if out.returncode:
            return ""
        return next((l.removeprefix("password=") for l in out.stdout.splitlines() if l.startswith("password=")), "")

    def latest_kiosk_release():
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

    # Says what is newer than the kiosk files the suite installed, or nothing when they are current or their source is unknown
    def kiosk_behind():
        src = core.kiosk_source()
        if src.get("repo") and src.get("commit"):
            count = core.commits_behind(src)
            return f"{count} new change{'s' if count != 1 else ''}" if count else ""
        if src.get("release"):
            latest = core.latest_kiosk_release()
            return latest if latest != src["release"] else ""
        return ""

    def paths():
        repo = kiosk_source().get("repo")
        rows = [
            ("Errors", "YouTube TV kiosk error log", KIOSK_ERRORS) if not WINDOWS else None,
            (
                NAME,
                "Kiosk files",
                LOCALAPPDATA / "Programs" / KEY if WINDOWS else HOME / ".local" / "bin" / "youtube-tv-kiosk.sh",
            ),
            (NAME, "Kiosk git checkout", Path(repo)) if repo else None,
            (NAME, "Controller profile", HOME / "youtube-tv.gamecontroller.amgp") if not WINDOWS else None,
        ]
        return [r for r in rows if r]

    core.kiosk_source, core.latest_kiosk_release, core.kiosk_behind = kiosk_source, latest_kiosk_release, kiosk_behind

    def fix_antimicrox(folder):
        if not core.WINDOWS:
            return
        ledger = core.read_json(core.LEDGER)
        before = ledger.setdefault("registry-before", {})
        if ANTIMICROX_KEY not in before:
            before[ANTIMICROX_KEY] = _registry_key_exists(ANTIMICROX_KEY)
            before[ANTIMICROX_KEY.rsplit("\\", 1)[0]] = _registry_key_exists(ANTIMICROX_KEY.rsplit("\\", 1)[0])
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

    core.PORTABLE_FIXES["antimicrox"] = fix_antimicrox
    core.PORTABLE_CLEANUPS["antimicrox"] = clean_antimicrox

    # The Windows kiosk also gets a Start menu shortcut that hands it AntiMicroX the way its Steam shortcut does
    class Kiosk(core.UserFiles):
        # Its entry names the Brave and AntiMicroX it runs, so it is written again in case they moved (BUG-33)
        rewrite_launcher = True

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
            args = [core.kiosk_data_option().strip()] if core.kiosk_data_option() else []
            for flag, exe in (("-BravePath", "brave.exe"), ("-AntiMicroX", "antimicrox.exe")):
                found = steam_games.find_exe(exe)
                if found:
                    args.append(f'{flag} "{found}"')
            core.add_to_start_menu(c.name, core.dest_path(c.spec.files[0][1]) / "youtube-tv-kiosk.exe", " ".join(args))

        @classmethod
        def disable(cls, c):
            core.start_menu(c.name).unlink(missing_ok=True)
            super().disable(c)

    # Moves the kiosk an older suite put in %LOCALAPPDATA%\Programs, and the data the kiosk kept in
    # %LOCALAPPDATA%\YouTubeTVKiosk, into the suite's own folders. Each is one rename on the same drive, which Windows
    # refuses while the kiosk runs, so nothing is half moved and it tries again on the next refresh. True when anything moved
    def move_kiosk():
        if not core.WINDOWS:
            return False
        moved = False
        owned = core._owned()
        old_dir, new_dir = core.KIOSK_OLD_DIR, core.KIOSK_DIR
        if str(old_dir) in owned and old_dir.is_dir() and not os.path.lexists(new_dir):
            try:
                new_dir.parent.mkdir(parents=True, exist_ok=True)
                old_dir.rename(new_dir)
            except OSError:
                return False
            owned.discard(str(old_dir))
            owned.add(str(new_dir))
            core._save_owned(owned)
            moved = True
        # The data moves only once the kiosk there can be told where it is, and only data the suite's kiosk made. A kiosk
        # the owner ran before the suite keeps its data, and the suite's kiosk starts from a copy of it
        old_data, data = core.KIOSK_OLD_DATA, core.KIOSK_DATA
        if old_data.is_dir() and not data.exists() and "$DataRoot" in core._read_text(new_dir / "youtube-tv-kiosk.ps1"):
            data.parent.mkdir(parents=True, exist_ok=True)
            try:
                if core.existed_before(core.BY_KEY[KEY]):
                    shutil.copytree(old_data, data)
                else:
                    old_data.rename(data)
                moved = True
            except OSError:
                # A copy that stopped halfway goes again, so the kiosk keeps its old data until a whole copy is there
                shutil.rmtree(data, ignore_errors=True)
        return moved

    # The kiosk's Start menu entry and Steam shortcut follow it to its new place and data folder
    def after_move():
        kiosk = core.BY_KEY.get(KEY)
        if kiosk and core.UserFiles.state(kiosk):
            core.Kiosk.add_launcher(kiosk)
            for problem in core.repoint_steam():
                print(f"Couldn't update {problem}")

    # A kiosk update may have installed the suite's own Brave or AntiMicroX, which its Start menu entry names (BUG-33)
    def after_update(changed):
        kiosk = core.BY_KEY.get(KEY)
        if not kiosk or kiosk.key not in changed or core.KINDS[kiosk.spec.kind] is not core.Kiosk or not core.Kiosk.state(kiosk):
            return []
        try:
            core.Kiosk.add_launcher(kiosk)
        except (core.SuiteError, OSError) as e:
            return [f"{kiosk.name}: {e}"]
        return []

    component = core.Component(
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
        + (
            ", with Steam Input set to Forced Off for the shortcut"
            if core.WINDOWS
            else " in the suite's own Flatpak installation"
        ),
        needs=("Brave.Brave", "AntiMicroX.antimicrox")
        if core.WINDOWS
        else ("com.brave.Browser", "io.github.antimicrox.antimicrox"),
    )
    needs = {}
    if core.WINDOWS:
        needs = {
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
                windows=core.own_copy(
                    "brave", "brave/brave-browser", r"brave-v[\d.]+-win32-x64\.zip", (), exe="brave.exe", checksum=True
                ),
            ),
        }
    core.Kiosk, core.move_kiosk = Kiosk, move_kiosk
    core.add_plugin(
        core.Plugin(
            KEY,
            component=component,
            before="decky-panel",
            needs=needs,
            kinds={"kiosk": Kiosk},
            behind=lambda: core.kiosk_behind(),
            source=lambda: core.kiosk_source(),
            events_start=events_start,
            events=lambda pos: kiosk_events(pos),
            paths=paths,
            restart_targets=lambda: [kiosk_target()],
            migrate=lambda: core.move_kiosk(),
            after_migrate=after_move,
            after_update=after_update,
        )
    )
