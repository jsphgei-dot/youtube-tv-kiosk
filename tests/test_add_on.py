# Tests the suite add-on against an htpc checkout, beside this one or named by HTPC_REPO
# HTPC_REPO=~/htpc python3 tests/test_add_on.py
import importlib
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
SUITE = Path(os.environ.get("HTPC_REPO") or HERE.parent / "htpc") / "shared/suite"
sys.path.insert(0, str(SUITE))

import add_ons  # noqa: E402
import restart  # noqa: E402
import steam_games  # noqa: E402
import steam_input_check  # noqa: E402

# Tests never look for, close or start the programs really running on this PC
restart.find = lambda targets: []


def touch(path, text=""):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


class AddOnTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = Path(folder.name)
        (self.tmp / "add-ons").mkdir()
        (self.tmp / "add-ons/youtube-tv-kiosk").symlink_to(HERE / "suite")
        self.patch(add_ons, "FOLDER", self.tmp / "add-ons")

    def patch(self, target, name, value):
        patcher = mock.patch.object(target, name, value)
        self.addCleanup(patcher.stop)
        return patcher.start()

    # The suite as it loads on a platform, with the kiosk's part and the add-on's own module
    def load(self, platform):
        import suite_common
        import suite_core

        with mock.patch.object(sys, "platform", platform), mock.patch.object(subprocess, "CREATE_NO_WINDOW", 0, create=True):
            importlib.reload(suite_common)
            self.core = importlib.reload(suite_core)
        self.assertEqual([a.key for a in add_ons.ADD_ONS], ["youtube-tv-kiosk"])
        self.add_on = add_ons.ADD_ONS[0]
        self.module = _Module(self.add_on)
        self.patch(self.core, "SHARE", self.tmp / "share")
        self.patch(self.core, "OWNED", self.tmp / "owned")
        return self.core, self.core.BY_KEY["youtube-tv-kiosk"]


# The loader keeps the module out of sys.modules, so its globals are reached through one of its functions
class _Module:
    def __init__(self, add_on):
        self.names = type(add_on).register.__globals__

    def __getattr__(self, name):
        try:
            return self.names[name]
        except KeyError:
            raise AttributeError(name)


class Linux(AddOnTest):
    def setUp(self):
        super().setUp()
        self.core, self.kiosk = self.load("linux")

    @unittest.skipIf(sys.platform == "win32", "Flatpak and bash only run on Linux")
    def test_the_part_needs_brave_and_antimicrox_and_restarts_its_launcher(self):
        core = self.core
        self.assertIn(self.kiosk, core.AVAILABLE)
        self.assertIn(self.kiosk, core.SCRIPTS)
        self.assertEqual(self.kiosk.needs, ("com.brave.Browser", "io.github.antimicrox.antimicrox"))
        self.assertTrue(core.file_targets(self.kiosk)[0].script.endswith("youtube-tv-kiosk.sh"))
        self.assertEqual(core.restart_targets(self.kiosk, False, {"com.brave.Browser"}), [restart.Target("Brave", flatpak="com.brave.Browser")])

    def test_every_extension_file_the_launcher_copies_is_placed_and_staged(self):
        needed = set(re.search(r"\nfor file in ([^;]+); do\n", (HERE / "linux/youtube-tv-kiosk.sh").read_text()).group(1).split())
        self.assertLessEqual(needed, {src for src, _, _ in self.kiosk.spec.files})
        staged = re.search(r"\n    for file in ([^;]+); do\n", (HERE / "suite/stage.sh").read_text()).group(1).split()
        self.assertLessEqual(needed, set(staged) | {"inject.js"})

    def test_turning_it_on_installs_what_it_needs(self):
        core = self.core
        with (
            mock.patch.object(core, "is_enabled", side_effect=[False, True]),
            mock.patch.object(core, "remember"),
            mock.patch.object(core.UserFiles, "enable"),
            mock.patch.object(core, "installed_packages", return_value={"com.brave.Browser"}),
            mock.patch.object(core.Flatpak, "install") as install,
        ):
            core.set_state(self.kiosk, True)
        install.assert_called_once_with("io.github.antimicrox.antimicrox", "io.github.antimicrox.antimicrox", core.SUITE_FLATPAK)

    def record(self, text):
        touch(self.tmp / "share/kiosk-source.json", text)

    def test_a_checkout_counts_the_commits_it_is_behind(self):
        self.record('{"repo": "/k", "commit": "abc"}')
        with mock.patch.object(self.core, "commits_behind", return_value=2):
            self.assertEqual(self.add_on.behind(), "2 new changes")
            self.assertEqual(self.core.add_ons_behind(), ({"youtube-tv-kiosk": "YouTube TV kiosk (2 new changes)"}, []))
        self.assertEqual(self.add_on.repo(), "/k")
        # Only just added, so the next install fills in its commit
        self.record('{"repo": "/k", "commit": ""}')
        self.assertEqual(self.add_on.behind(), "")

    def test_a_release_compares_tags(self):
        touch(self.tmp / "share/kiosk-source.json", '\ufeff{"release": "v1.4"}')
        for latest, behind in (("v1.5", "v1.5"), ("v1.4", "")):
            with mock.patch.dict(self.module.names, latest_release=lambda: latest):
                self.assertEqual(self.add_on.behind(), behind)
        (self.tmp / "share/kiosk-source.json").unlink()
        self.assertEqual(self.add_on.behind(), "")

    def test_the_latest_release_without_gh_uses_the_git_sign_in(self):
        core = self.core
        fill = mock.Mock(returncode=0, stdout="protocol=https\nhost=github.com\nusername=me\npassword=tok123\n")
        with (
            mock.patch.object(core, "which", side_effect=lambda n: None if n == "gh" else "git"),
            mock.patch.object(core, "run", return_value=fill) as run,
            mock.patch.object(core, "fetch_json", return_value={"tag_name": "v1.10"}) as fetch,
        ):
            self.assertEqual(self.module.latest_release(), "v1.10")
        self.assertEqual(run.call_args.kwargs["env"]["GCM_INTERACTIVE"], "never")
        self.assertEqual(fetch.call_args.args[2], {"Authorization": "Bearer tok123"})

    def test_an_error_becomes_a_banner_with_the_steps(self):
        log = self.tmp / "errors.jsonl"
        touch(log, '{"time": 5, "title": "YouTube TV couldn\'t start", "detail": "AntiMicroX isn\'t installed."}\n')
        with mock.patch.object(type(self.add_on), "error_log", log):
            (event,), pos = steam_input_check.add_on_events(self.add_on, 0)
            self.assertEqual(steam_input_check.add_on_events(self.add_on, pos)[0], [])
        self.assertEqual((event["title"], event["detail"]), ("YouTube TV couldn't start", "AntiMicroX isn't installed."))
        self.assertEqual(event["steps"], list(self.add_on.error_steps))

    def test_the_error_log_is_in_the_paths_list(self):
        self.assertIn(("Errors", "YouTube TV kiosk error log", self.add_on.error_log), self.add_on.paths())

    def test_the_controller_layout_sends_keys_and_volume(self):
        folder = steam_games.layout_folder("youtube-tv-kiosk")
        text = (HERE / "suite/steam-layouts" / folder / "controller_xboxone.vdf").read_text(encoding="utf-8")
        for word in ("RETURN", "ESCAPE", "VOLUME_UP", "VOLUME_DOWN"):
            self.assertIn(word, text)

    # Runs the real staging script the way the suite's installer does, in a home of its own
    @unittest.skipIf(sys.platform == "win32", "Flatpak and bash only run on Linux")
    def test_staging_from_this_checkout_places_every_file_and_records_it(self):
        share = self.tmp / "data/htpc-suite"
        touch(share / "source.json", json.dumps({"repo": str(SUITE.parents[1])}))
        env = dict(os.environ, HOME=str(self.tmp), XDG_DATA_HOME=str(self.tmp / "data"))
        subprocess.run(["bash", str(HERE / "suite/install.sh")], env=env, check=True, capture_output=True)
        add_on = share / "add-ons/youtube-tv-kiosk"
        self.assertTrue((add_on / "add_on.py").exists())
        # The add-on from an earlier install is replaced from the checkout
        touch(add_on / "stage.sh", (HERE / "suite/stage.sh").read_text() + "# old\n")
        installer = (SUITE.parents[1] / "linux/install.sh").read_text()
        functions = "".join(re.search(rf"(?ms)^{name}\(\) .*?^}}\n", installer).group(0) for name in ("render", "stage_add_ons", "source_record"))
        touch(share / "files/youtube-tv-kiosk/ublock-origin/manifest.json", "{}")
        touch(share / "files/config/steam-games.toml", "# list\n")
        script = f'set -euo pipefail\nshared={SUITE.parent}\nSHARE="{share}"\nBIN=$HOME/.local/bin\nFILES=$SHARE/files\nsay() {{ :; }}\nwarn() {{ echo "warn: $*"; }}\n{functions}\nstage_add_ons\n'
        out = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True)
        self.assertEqual((out.returncode, out.stdout, out.stderr), (0, "", ""))
        staged = share / "files/youtube-tv-kiosk"
        for name, _, _ in self.kiosk.spec.files:
            self.assertTrue((staged / name).exists(), name)
        self.assertNotIn("@HOME@", (staged / "youtube-tv-kiosk.desktop").read_text())
        self.assertNotIn("# old", (add_on / "stage.sh").read_text())
        self.assertIn('title = "youtube-tv-kiosk"', (share / "files/config/steam-games.toml").read_text())
        record = json.loads((share / "kiosk-source.json").read_text())
        self.assertEqual(record["repo"], str(HERE))
        self.assertTrue(record["commit"])


class Windows(AddOnTest):
    def setUp(self):
        super().setUp()
        self.core, self.kiosk = self.load("win32")
        self.paths = {
            "KIOSK_DIR": self.tmp / "share/programs/youtube-tv-kiosk",
            "KIOSK_DATA": self.tmp / "share/program-data/youtube-tv-kiosk",
            "KIOSK_OLD_DIR": self.tmp / "Programs/youtube-tv-kiosk",
            "KIOSK_OLD_DATA": self.tmp / "YouTubeTVKiosk",
        }

    def test_the_kiosk_runs_from_the_suites_programs(self):
        self.assertEqual(self.core.dest_path(self.kiosk.spec.files[0][1]), self.tmp / "share/programs/youtube-tv-kiosk")

    def test_it_needs_the_suites_own_brave_and_antimicrox(self):
        core, kiosk = self.core, self.kiosk
        self.assertEqual(set(kiosk.needs), set(core.OWN_NEEDS))
        for need in core.OWN_NEEDS.values():
            self.assertTrue(core.Release.own(need), need.key)
        self.assertTrue(core.OWN_NEEDS["Brave.Brave"].spec.checksum)
        with mock.patch.object(core.Release, "installed", return_value=""):
            self.assertEqual(core.missing_needs(kiosk, {"Brave.Brave", "AntiMicroX.antimicrox"}), ["AntiMicroX.antimicrox", "Brave.Brave"])
        with (
            mock.patch.object(core.Release, "installed", return_value="v1"),
            mock.patch.object(core.Release, "outdated", return_value=set()),
            mock.patch.object(core, "upgradable_winget", return_value={"Brave.Brave", "Other.App"}),
        ):
            self.assertEqual(core.missing_needs(kiosk, set()), [])
            self.assertEqual(core.newer_packages(), {"Other.App"})
        with mock.patch.object(restart, "WINDOWS", True):
            targets = core.restart_targets(kiosk, False, {"Brave.Brave"})
        self.assertEqual(targets[0].folder, str(core.SHARE / "programs/brave"))

    # On 20 November 2026 the entry kept the shared Brave and AntiMicroX after the suite installed its own (BUG-33)
    def test_the_start_menu_entry_is_written_again_when_it_exists(self):
        core = self.core
        kind = core.KINDS["kiosk"]
        touch(self.tmp / "kiosk.lnk")
        with (
            mock.patch.object(core, "AVAILABLE", [self.kiosk]),
            mock.patch.object(kind, "launcher", return_value=self.tmp / "kiosk.lnk"),
            mock.patch.object(kind, "state", return_value=True),
            mock.patch.object(kind, "add_launcher") as add,
        ):
            core.place_launchers()
        add.assert_called_once_with(self.kiosk)

    def move(self, before, script="param([string]$DataRoot)", folder="KIOSK_OLD_DIR"):
        touch(self.paths[folder] / "youtube-tv-kiosk.ps1", script)
        touch(self.paths["KIOSK_OLD_DATA"] / "profile/Default/Cookies", "login")
        if folder == "KIOSK_OLD_DIR":
            self.core._save_owned({str(self.paths[folder])})
        with mock.patch.object(self.core, "existed_before", return_value=before), mock.patch.dict(self.module.names, self.paths):
            return self.add_on.before_refresh(), self.module.data_option()

    def test_the_kiosk_and_its_data_move_into_the_suites_folders(self):
        moved, option = self.move(False)
        self.assertTrue(moved)
        self.assertFalse(self.paths["KIOSK_OLD_DIR"].exists())
        self.assertFalse(self.paths["KIOSK_OLD_DATA"].exists())
        self.assertEqual((self.paths["KIOSK_DATA"] / "profile/Default/Cookies").read_text(), "login")
        self.assertEqual(self.core._owned(), {str(self.paths["KIOSK_DIR"])})
        self.assertEqual(option, f'-DataRoot "{self.paths["KIOSK_DATA"]}" ')

    # v1.9 would stop at an option it doesn't know, and an empty profile would lose the login
    def test_old_data_stays_until_the_kiosk_can_be_told_where_the_new_one_is(self):
        _, option = self.move(False, "param([string]$UserAgent)")
        self.assertTrue((self.paths["KIOSK_OLD_DATA"] / "profile/Default/Cookies").exists())
        self.assertFalse(self.paths["KIOSK_DATA"].exists())
        self.assertEqual(option, "")

    def test_a_kiosk_the_owner_ran_first_keeps_its_data(self):
        _, option = self.move(True, folder="KIOSK_DIR")
        for name in ("KIOSK_OLD_DATA", "KIOSK_DATA"):
            self.assertEqual((self.paths[name] / "profile/Default/Cookies").read_text(), "login")
        self.assertTrue(option.startswith("-DataRoot"))

    def test_a_running_kiosk_is_left_where_it_is(self):
        with mock.patch.object(Path, "rename", side_effect=PermissionError("in use")):
            moved, _ = self.move(False)
        self.assertFalse(moved)
        self.assertEqual(self.core._owned(), {str(self.paths["KIOSK_OLD_DIR"])})

    def test_it_closes_through_its_browser_window(self):
        proc = restart.Proc
        table = {
            30: proc(30, 10, "youtube-tv-kiosk.exe", command="k", path="C:\\k\\youtube-tv-kiosk.exe"),
            35: proc(35, 30, "powershell.exe", command="powershell"),
            40: proc(40, 35, "brave.exe", command="brave.exe --kiosk"),
            60: proc(60, 10, "brave.exe", command="brave.exe"),
        }
        (running,) = restart.find_windows(self.kiosk.restarts, table)
        self.assertEqual((running.root, running.close), (30, [40]))

    def test_the_staging_script_uses_functions_the_installer_has(self):
        script = (HERE / "suite/stage.ps1").read_text(encoding="utf-8")
        for name in ("Copy-Fresh", "Invoke-Probe"):
            self.assertIn(name, (SUITE.parents[1] / "windows/install.ps1").read_text(encoding="utf-8"))
            self.assertIn(name, script)


if __name__ == "__main__":
    unittest.main()
