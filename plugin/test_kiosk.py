# The suite's tests for the kiosk plugin. They reuse the suite's test helpers, so they need a suite checkout:
# HTPC_REPO=../htpc HTPC_PLUGIN_DIR=plugin python -m unittest discover -s plugin -p "test_*.py"
import os
import sys
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parent
REPO = Path(os.environ.get("HTPC_REPO") or PLUGIN.parent.parent / "htpc").resolve()
os.environ["HTPC_PLUGIN_DIR"] = str(PLUGIN)
sys.path[:0] = [str(REPO / "shared/suite/tests"), str(REPO / "shared/suite")]

import test_suite  # noqa: E402

globals().update(
    {
        k: v
        for k, v in vars(test_suite).items()
        if not k.startswith("__") and not isinstance(v, type(unittest.TestCase)) or k in ("Path",)
    }
)


class KioskSteamGames(test_suite.SteamGames):
    def test_kiosk_layout_sends_keys_and_volume(self):
        m = steam_games.load_manifest(HERE / "steam-games.toml")
        kiosk = next(a["title"] for a in steam_games.all_apps(m) if a["appid"] == 2499359185)
        text = (HERE.parent / "steam-controller-layouts" / steam_games.layout_folder(kiosk) / "controller_xboxone.vdf").read_text(
            encoding="utf-8"
        )
        for binding in (
            "key_press RETURN",
            "key_press ESCAPE",
            "key_press VOLUME_DOWN",
            "key_press VOLUME_UP",
            "key_press UP_ARROW",
        ):
            self.assertIn(binding, text)


class KioskWindowsComponents(test_suite.WindowsComponents):
    def test_windows_parts(self):
        core = self.load_as("win32")
        self.assertTrue(core.WINDOWS)
        keys = set(core.BY_KEY)
        self.assertTrue({"retroarch", "dolphin", "rom-share", "rom-links", "steam-games", "l3r3-quit", "steam-autostart"} <= keys)
        self.assertTrue({"steam", "developer-mode", "vigembus"} <= keys)
        self.assertFalse(
            {"autologin", "usb-wake", "emudeck-couch", "phone-screen", "window-rules", "decky-loader", "emudeck"} & keys
        )
        # Every emulator is the suite's own portable copy in its own folder, apart from any copy the owner has
        for key in ("dolphin", "retroarch", "melonds", "azahar", "pcsx2", "cemu"):
            spec = core.BY_KEY[key].spec
            self.assertEqual(spec.kind, "release", key)
            self.assertEqual(core.dest_path(spec.dest), core.SHARE / "programs" / key)
            self.assertTrue(spec.portable, key)
        self.assertEqual(core.BY_KEY["vigembus"].spec.kind, "winget")
        kiosk = core.dest_path(core.BY_KEY["youtube-tv-kiosk"].spec.files[0][1])
        self.assertEqual(kiosk, core.SHARE / "programs/youtube-tv-kiosk")
        self.assertEqual(kiosk, core.KIOSK_DIR)
        linux = set(self.load_as("linux").BY_KEY)
        self.assertFalse({"developer-mode", "vigembus"} & linux)

    # On 20 November 2026 the entry kept the shared Brave and AntiMicroX after the suite installed its own (BUG-33)
    def test_the_kiosk_start_menu_entry_is_written_again_when_it_exists(self):
        core = self.load_as("win32")
        tmp = Path(tempfile.mkdtemp())
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        touch(tmp / "kiosk.lnk")
        with (
            mock.patch.object(core, "AVAILABLE", [kiosk]),
            mock.patch.object(core.Kiosk, "launcher", return_value=tmp / "kiosk.lnk"),
            mock.patch.object(core.Kiosk, "state", return_value=True),
            mock.patch.object(core.Kiosk, "add_launcher") as add,
        ):
            core.place_launchers()
        add.assert_called_once_with(kiosk)


class KioskWhereThingsAre(test_suite.WhereThingsAre):
    def test_every_listed_path_is_named_once_and_the_kiosk_error_log_is_there_on_linux(self):
        import suite_gui

        with mock.patch.object(suite_gui.core, "read_json", return_value={}):
            paths = suite_gui.important_paths()
        names = [name for _, name, _ in paths]
        self.assertEqual(len(names), len(set(names)))
        self.assertNotIn("Suite git checkout", names, "a checkout with no source record is left out")
        self.assertIn("Popup history", names)
        if sys.platform != "win32":
            self.assertIn(
                ("Errors", "YouTube TV kiosk error log", sys.modules["suite_common"].plugin_modules()[0].KIOSK_ERRORS), paths
            )


class KioskUpdates(test_suite.Updates):
    def test_the_suite_places_every_extension_file_the_kiosk_launcher_copies(self):
        launcher = Path(__file__).resolve().parents[4] / "youtube-tv-kiosk" / "linux" / "youtube-tv-kiosk.sh"
        if not launcher.exists():
            self.skipTest("no youtube-tv-kiosk checkout next to this repo")
        needed = set(re.search(r"\nfor file in ([^;]+); do\n", launcher.read_text()).group(1).split())
        placed = {src for src, _, _ in self.core.BY_KEY["youtube-tv-kiosk"].spec.files}
        install = (Path(__file__).resolve().parents[3] / "linux" / "install.sh").read_text()
        copied = set(re.search(r"\n    for f in ([^;]+); do\n", install).group(1).split())
        self.assertLessEqual(needed, placed)
        self.assertLessEqual(needed, copied)

    def test_kiosk_is_behind_when_brave_has_an_update(self):
        core = self.core
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        with (
            mock.patch.object(core, "installed_packages", return_value=set(kiosk.needs)),
            mock.patch.object(core, "flatpak_updates", return_value={"com.brave.Browser"}),
            mock.patch.object(core, "all_states", return_value={kiosk.key: True}),
        ):
            self.assertEqual(core.needs_outdated([kiosk]), {kiosk.key})
        with (
            mock.patch.object(core, "installed_packages", return_value=set(kiosk.needs)),
            mock.patch.object(core, "flatpak_updates", return_value={"com.brave.Browser"}),
            mock.patch.object(core, "all_states", return_value={kiosk.key: False}),
        ):
            self.assertEqual(core.needs_outdated([kiosk]), set())

    def test_kiosk_that_is_on_without_antimicrox_is_behind_and_the_update_installs_it(self):
        core = self.core
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        with (
            mock.patch.object(core, "installed_packages", return_value={"com.brave.Browser"}),
            mock.patch.object(core, "flatpak_updates", return_value=set()),
            mock.patch.object(core, "all_states", return_value={kiosk.key: True}),
        ):
            self.assertEqual(core.needs_outdated([kiosk]), {kiosk.key})
        with (
            mock.patch.object(core, "installed_packages", return_value={"com.brave.Browser"}),
            mock.patch.object(core, "flatpak_updates", return_value=set()),
            mock.patch.object(core.Flatpak, "install") as install,
        ):
            core.update_needs(kiosk)
        install.assert_called_once_with("io.github.antimicrox.antimicrox", "io.github.antimicrox.antimicrox", core.SUITE_FLATPAK)

    def test_switching_the_kiosk_on_installs_what_it_needs(self):
        core = self.core
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        with (
            mock.patch.object(core, "is_enabled", side_effect=[False, True]),
            mock.patch.object(core, "remember"),
            mock.patch.object(core.UserFiles, "enable"),
            mock.patch.object(core, "installed_packages", return_value={"com.brave.Browser"}),
            mock.patch.object(core.Flatpak, "install") as install,
        ):
            core.set_state(kiosk, True)
        install.assert_called_once_with("io.github.antimicrox.antimicrox", "io.github.antimicrox.antimicrox", core.SUITE_FLATPAK)

    def test_refresh_places_new_files_of_a_part_that_is_on(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        for name, _, _ in kiosk.spec.files[:1] + kiosk.spec.files[-1:]:
            touch(tmp / "files" / kiosk.key / name)
        with (
            mock.patch.object(core, "FILES", tmp / "files"),
            mock.patch.object(core, "HOME", tmp),
            mock.patch.object(core, "OWNED", tmp / "owned"),
            mock.patch.object(core, "AVAILABLE", [kiosk]),
            mock.patch.object(core, "SCRIPTS", [kiosk]),
        ):
            entry = core.dest_path(kiosk.spec.files[-1][1])
            core.refresh_user_files()
            self.assertFalse(entry.exists())
            touch(core.dest_path(kiosk.spec.files[0][1]))
            core.refresh_user_files()
            self.assertTrue(entry.exists())

    @unittest.skipIf(sys.platform == "win32", "making links needs Developer Mode on Windows")
    def test_refresh_leaves_a_part_run_from_its_own_checkout_alone(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        for name, _, _ in kiosk.spec.files[:1] + kiosk.spec.files[-1:]:
            touch(tmp / "files" / kiosk.key / name)
        touch(tmp / "checkout/youtube-tv-kiosk.sh")
        with (
            mock.patch.object(core, "FILES", tmp / "files"),
            mock.patch.object(core, "HOME", tmp),
            mock.patch.object(core, "OWNED", tmp / "owned"),
            mock.patch.object(core, "AVAILABLE", [kiosk]),
            mock.patch.object(core, "SCRIPTS", [kiosk]),
        ):
            script = core.dest_path(kiosk.spec.files[0][1])
            script.parent.mkdir(parents=True, exist_ok=True)
            script.symlink_to(tmp / "checkout/youtube-tv-kiosk.sh")
            core.refresh_user_files()
            self.assertFalse(core.dest_path(kiosk.spec.files[-1][1]).exists())
            self.assertTrue(script.is_symlink())

    def test_update_takes_needed_flatpaks_only_from_the_suites_installation(self):
        core = self.core
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        updates = {"com.brave.Browser"}
        with (
            mock.patch.object(core, "installed_packages", return_value=set(kiosk.needs)),
            mock.patch.object(core, "flatpak_updates", return_value=updates),
            mock.patch.object(core, "all_states", return_value={kiosk.key: True}),
            mock.patch.object(core, "kinds_outdated", return_value=set()),
            mock.patch.object(core, "repoint_steam", return_value=[]),
            mock.patch.object(core, "check") as check,
        ):
            self.assertEqual(core.update([kiosk.key]), [])
        check.assert_called_once_with(
            ["flatpak", "update", core.SUITE_FLATPAK, "-y", "--noninteractive", "com.brave.Browser"], "updating com.brave.Browser"
        )

    def test_kiosk_checkout_counts_commits_it_is_behind(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        (tmp / "kiosk-source.json").write_text('{"repo": "/k", "commit": "abc"}')

        def git(repo, *args):
            return mock.Mock(stdout="2\n" if args[0] == "rev-list" else "")

        with mock.patch.object(core, "KIOSK_SOURCE", tmp / "kiosk-source.json"), mock.patch.object(core, "git", side_effect=git):
            self.assertEqual(core.kiosk_behind(), "2 new changes")

    def test_kiosk_release_compares_tags(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        (tmp / "kiosk-source.json").write_text('{"release": "v1.4"}', encoding="utf-8-sig")
        with mock.patch.object(core, "KIOSK_SOURCE", tmp / "kiosk-source.json"):
            with mock.patch.object(core, "latest_kiosk_release", return_value="v1.5"):
                self.assertEqual(core.kiosk_behind(), "v1.5")
            with mock.patch.object(core, "latest_kiosk_release", return_value="v1.4"):
                self.assertEqual(core.kiosk_behind(), "")
        with mock.patch.object(core, "KIOSK_SOURCE", tmp / "missing.json"):
            self.assertEqual(core.kiosk_behind(), "")

    def test_kiosk_release_without_gh_uses_the_git_sign_in(self):
        core = self.core
        fill = mock.Mock(returncode=0, stdout="protocol=https\nhost=github.com\nusername=me\npassword=tok123\n")
        with (
            mock.patch.object(core, "which", side_effect=lambda n: None if n == "gh" else "git"),
            mock.patch.object(core, "run", return_value=fill) as run,
            mock.patch.object(core, "fetch_json", return_value={"tag_name": "v1.10"}) as fetch,
        ):
            self.assertEqual(core.latest_kiosk_release(), "v1.10")
        self.assertEqual(run.call_args.kwargs["env"]["GCM_INTERACTIVE"], "never")
        self.assertEqual(fetch.call_args.args[2], {"Authorization": "Bearer tok123"})

    def test_kiosk_update_pulls_its_checkout_and_reinstalls_quietly(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        (tmp / "kiosk-source.json").write_text('{"repo": "/k", "commit": "abc"}')
        with (
            mock.patch.object(core, "source", return_value={"repo": "/h", "commit": "a"}),
            mock.patch.object(core, "suite_behind", return_value=0),
            mock.patch.object(core, "kiosk_behind", return_value="1 new change"),
            mock.patch.object(core, "KIOSK_SOURCE", tmp / "kiosk-source.json"),
            mock.patch.object(core, "UPDATE_LOG", tmp / "log"),
            mock.patch.object(core, "UPDATE_RESULT", tmp / "result"),
            mock.patch.object(core, "git", return_value=mock.Mock(stdout="")),
            mock.patch.object(core, "fast_forward") as ff,
            mock.patch.object(core.subprocess, "Popen") as popen,
        ):
            self.assertTrue(core.update_suite())
        ff.assert_called_once_with("/k")
        plan = json.loads((tmp / "suite-update-plan.json").read_text())
        self.assertEqual(plan["command"], ["bash", str(Path("/h/linux/install.sh")), "--from-tray"])
        self.assertTrue(popen.call_args.args[0][1].endswith("update_guard.py"))
        self.assertTrue(popen.call_args.kwargs["start_new_session"])


class KioskSteamInputCheck(test_suite.SteamInputCheck):
    def test_a_kiosk_error_becomes_a_banner_with_the_suite_steps(self):
        log = self.tmp / "kiosk" / "errors.jsonl"
        log.parent.mkdir()
        log.write_text('{"time": 5, "title": "YouTube TV couldn\'t start", "detail": "AntiMicroX isn\'t installed."}\n')
        with mock.patch.object(sys.modules["suite_common"].plugin_modules()[0], "KIOSK_ERRORS", log):
            events, pos = sys.modules["suite_common"].plugin_modules()[0].kiosk_events(0)
            self.assertEqual(sys.modules["suite_common"].plugin_modules()[0].kiosk_events(pos)[0], [])
        self.assertEqual(
            events,
            [
                {
                    "time": 5,
                    "session": None,
                    "title": "YouTube TV couldn't start",
                    "detail": "AntiMicroX isn't installed.",
                    "steps": sys.modules["suite_common"].plugin_modules()[0].KIOSK_STEPS,
                }
            ],
        )


class KioskRestarts(test_suite.Restarts):
    def test_windows_programs_start_again_through_steam_or_their_launcher(self):
        P = restart.Proc
        table = {
            10: P(10, 1, "explorer.exe"),
            20: P(20, 10, "steam.exe"),
            30: P(30, 20, "youtube-tv-kiosk.exe", command='"C:\\k\\youtube-tv-kiosk.exe"', path="C:\\k\\youtube-tv-kiosk.exe"),
            40: P(40, 30, "brave.exe", command="brave.exe --kiosk"),
            41: P(41, 40, "brave.exe", command="brave.exe --type=renderer"),
            50: P(50, 10, "youtube-tv-kiosk.exe", command='"C:\\k\\youtube-tv-kiosk.exe"', path="C:\\k\\youtube-tv-kiosk.exe"),
            60: P(60, 50, "brave.exe", command="brave.exe --kiosk"),
        }
        found = restart.find_windows(restart.Target("Brave", exes=("brave.exe",)), table, appid=2499359185)
        by_root = {r.root: r for r in found}
        self.assertEqual(sorted(by_root), [30, 50])
        self.assertEqual(by_root[30].game, (2499359185 << 32) | 0x02000000)
        self.assertEqual((by_root[50].game, by_root[50].command, by_root[50].cwd), (0, '"C:\\k\\youtube-tv-kiosk.exe"', "C:\\k"))

    # The launcher has no window, so an update that asked it to close left the kiosk open (BUG-32)
    def test_the_windows_kiosk_closes_through_its_browser_window(self):
        P = restart.Proc
        table = {
            10: P(10, 2, "explorer.exe"),
            30: P(30, 10, "youtube-tv-kiosk.exe", command="kiosk", path="C:\\k\\youtube-tv-kiosk.exe"),
            35: P(35, 30, "powershell.exe", command="powershell"),
            40: P(40, 35, "brave.exe", command="brave.exe --kiosk"),
            41: P(41, 40, "brave.exe", command="brave.exe --type=renderer"),
            45: P(45, 35, "antimicrox.exe", command="antimicrox"),
            # Someone's own Brave window stays open
            60: P(60, 10, "brave.exe", command="brave.exe"),
        }
        # Named here since kiosk_target() on a Linux test runner looks for the Linux launcher
        (r,) = restart.find_windows(restart.Target("kiosk", exes=("youtube-tv-kiosk.exe",)), table)
        self.assertEqual((r.root, r.close), (30, [40]))


class KioskUpdateRestarts(test_suite.UpdateRestarts):
    @unittest.skipIf(sys.platform == "win32", "Linux restarts Flatpaks, Windows restarts programs by exe")
    def test_updates_restart_the_programs_they_change(self):
        core = self.core
        kiosk, retroarch = core.BY_KEY["youtube-tv-kiosk"], core.BY_KEY["retroarch"]
        self.assertEqual(
            core.restart_targets(retroarch, True, set()), [restart.Target("RetroArch", flatpak="org.libretro.RetroArch")]
        )
        self.assertEqual(
            core.restart_targets(kiosk, False, {"com.brave.Browser"}), [restart.Target("Brave", flatpak="com.brave.Browser")]
        )
        self.assertEqual(core.restart_targets(kiosk, True, set()), [])

    def test_the_kiosk_restarts_only_when_its_files_change(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        name, rel, _ = kiosk.spec.files[0]
        touch(tmp / "files" / kiosk.key / name, "new")
        targets = []
        with (
            mock.patch.object(core, "FILES", tmp / "files"),
            mock.patch.object(core, "HOME", tmp),
            mock.patch.object(core, "OWNED", tmp / "owned"),
            mock.patch.object(core, "AVAILABLE", [kiosk]),
            mock.patch.object(core, "SCRIPTS", [kiosk]),
            mock.patch.object(core.restart, "restarting", side_effect=lambda t: targets.append(t) or contextlib.nullcontext()),
        ):
            touch(core.dest_path(rel), "old")
            touch(tmp / "owned", f"{core.dest_path(rel)}\n")
            core.refresh_user_files()
            core.refresh_user_files()
        self.assertEqual(targets, [[sys.modules["suite_common"].plugin_modules()[0].kiosk_target()], []])

    # On 20 November 2026 an unchanged kiosk stayed open, as it should, and the refresh then failed replacing its files
    def test_an_unchanged_open_kiosk_is_not_replaced(self):
        core = self.core
        tmp = Path(tempfile.mkdtemp())
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        name, rel, _ = kiosk.spec.files[0]
        touch(tmp / "files" / kiosk.key / name, "same")
        with (
            mock.patch.object(core, "FILES", tmp / "files"),
            mock.patch.object(core, "HOME", tmp),
            mock.patch.object(core, "OWNED", tmp / "owned"),
            mock.patch.object(core, "AVAILABLE", [kiosk]),
            mock.patch.object(core, "SCRIPTS", [kiosk]),
            mock.patch.object(core, "_remove") as remove,
            mock.patch.object(core.restart, "restarting", side_effect=lambda t: contextlib.nullcontext()),
        ):
            touch(core.dest_path(rel), "same")
            touch(tmp / "owned", f"{core.dest_path(rel)}\n")
            core.refresh_user_files()
        remove.assert_not_called()


class KioskKioskUpdateReporting(test_suite.KioskUpdateReporting):
    # The kiosk runs the suite's own Brave and AntiMicroX, so what the owner has installed never counts, and the
    # owner's winget copies are never upgraded
    def test_the_kiosk_needs_the_suites_own_brave_and_antimicrox(self):
        core = self.load_as("win32")
        kiosk = core.BY_KEY["youtube-tv-kiosk"]
        self.assertEqual(set(kiosk.needs), set(core.OWN_NEEDS))
        for need in core.OWN_NEEDS.values():
            self.assertTrue(core.Release.own(need), need.key)
        self.assertTrue(core.OWN_NEEDS["Brave.Brave"].spec.checksum)
        with mock.patch.object(core.Release, "installed", return_value=""):
            self.assertEqual(
                core.missing_needs(kiosk, {"Brave.Brave", "AntiMicroX.antimicrox"}), ["AntiMicroX.antimicrox", "Brave.Brave"]
            )
        with mock.patch.object(core.Release, "installed", return_value="v1"):
            self.assertEqual(core.missing_needs(kiosk, set()), [])
            with (
                mock.patch.object(core.Release, "outdated", return_value=set()),
                mock.patch.object(core, "upgradable_winget", return_value={"Brave.Brave", "Other.App"}),
            ):
                self.assertEqual(core.newer_packages(), {"Other.App"})
        with mock.patch.object(core.Release, "installed", return_value="v1"), mock.patch.object(core.Release, "update") as update:
            core.update_needs(kiosk, {"Brave.Brave"})
        update.assert_called_once_with(core.OWN_NEEDS["Brave.Brave"])
        # An update of the suite's copy only closes the copy running from the suite's folder
        with mock.patch.object(restart, "WINDOWS", True):
            targets = core.restart_targets(kiosk, False, {"Brave.Brave"})
        self.assertEqual(targets[0].folder, str(core.SHARE / "programs/brave"))


class KioskSeparablePrograms(test_suite.SeparablePrograms):
    def kiosk_paths(self):
        import suite_common

        paths = {
            "KIOSK_DIR": self.tmp / "share/programs/youtube-tv-kiosk",
            "KIOSK_DATA": self.tmp / "share/program-data/youtube-tv-kiosk",
            "KIOSK_OLD_DIR": self.tmp / "Programs/youtube-tv-kiosk",
            "KIOSK_OLD_DATA": self.tmp / "YouTubeTVKiosk",
        }
        for name, path in paths.items():
            for module in (self.core, sys.modules["suite_common"].plugin_modules()[0]):
                patcher = mock.patch.object(module, name, path)
                patcher.start()
                self.addCleanup(patcher.stop)
        for target, value in (("WINDOWS", True), ("OWNED", self.tmp / "owned")):
            patcher = mock.patch.object(self.core, target, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        return paths

    def test_the_suites_kiosk_and_its_data_move_into_the_suites_folders(self):
        p = self.kiosk_paths()
        touch(p["KIOSK_OLD_DIR"] / "youtube-tv-kiosk.ps1", "param([string]$DataRoot)")
        touch(p["KIOSK_OLD_DATA"] / "profile/Default/Cookies", "login")
        self.core._save_owned({str(p["KIOSK_OLD_DIR"])})
        with mock.patch.object(self.core, "existed_before", return_value=False):
            self.assertTrue(self.core.move_kiosk())
        self.assertFalse(p["KIOSK_OLD_DIR"].exists())
        self.assertFalse(p["KIOSK_OLD_DATA"].exists())
        self.assertEqual((p["KIOSK_DATA"] / "profile/Default/Cookies").read_text(), "login")
        self.assertEqual(self.core._owned(), {str(p["KIOSK_DIR"])})
        self.assertEqual(self.core.kiosk_data_option(), f'-DataRoot "{p["KIOSK_DATA"]}" ')

    def test_the_kiosk_keeps_its_old_data_until_it_can_be_told_where_the_new_one_is(self):
        p = self.kiosk_paths()
        touch(p["KIOSK_OLD_DIR"] / "youtube-tv-kiosk.ps1", "param([string]$UserAgent)")
        touch(p["KIOSK_OLD_DATA"] / "profile/Default/Cookies", "login")
        self.core._save_owned({str(p["KIOSK_OLD_DIR"])})
        with mock.patch.object(self.core, "existed_before", return_value=False):
            self.core.move_kiosk()
        # v1.9 would stop at an option it doesn't know, and an empty profile would lose the login
        self.assertTrue((p["KIOSK_OLD_DATA"] / "profile/Default/Cookies").exists())
        self.assertFalse(p["KIOSK_DATA"].exists())
        self.assertEqual(self.core.kiosk_data_option(), "")

    def test_a_kiosk_the_owner_ran_first_keeps_its_data_and_the_suites_starts_from_a_copy(self):
        p = self.kiosk_paths()
        touch(p["KIOSK_DIR"] / "youtube-tv-kiosk.ps1", "param([string]$DataRoot)")
        touch(p["KIOSK_OLD_DATA"] / "profile/Default/Cookies", "theirs")
        with mock.patch.object(self.core, "existed_before", return_value=True):
            self.core.move_kiosk()
        self.assertEqual((p["KIOSK_OLD_DATA"] / "profile/Default/Cookies").read_text(), "theirs")
        self.assertEqual((p["KIOSK_DATA"] / "profile/Default/Cookies").read_text(), "theirs")
        self.assertTrue(self.core.kiosk_data_option().startswith("-DataRoot"))

    def test_a_running_kiosk_is_left_where_it_is(self):
        p = self.kiosk_paths()
        touch(p["KIOSK_OLD_DIR"] / "youtube-tv-kiosk.exe")
        self.core._save_owned({str(p["KIOSK_OLD_DIR"])})
        with mock.patch.object(Path, "rename", side_effect=PermissionError("in use")):
            self.assertFalse(self.core.move_kiosk())
        self.assertTrue(p["KIOSK_OLD_DIR"].exists())
        self.assertEqual(self.core._owned(), {str(p["KIOSK_OLD_DIR"])})


# Only the tests written here, since each class inherits the suite's own
def load_tests(loader, tests, pattern):
    suite = unittest.TestSuite()
    for cls in [v for k, v in globals().items() if k.startswith("Kiosk") and isinstance(v, type)]:
        for name in vars(cls):
            if name.startswith("test_"):
                suite.addTest(cls(name))
    return suite
