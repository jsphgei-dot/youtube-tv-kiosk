#!/usr/bin/env python3
# Builds the Linux and Windows release zips from the pushed main branch and publishes them as a GitHub release
#   python tools/release.py v1.6 --notes notes.md [--dry-run] [--skip-tests]
# The notes file holds the changes only: the uBlock Origin line and the SHA256 lines are added here.
# Needs git, gh (logged in) and npm, and on Windows builds the launcher exe with the C# compiler that ships with Windows.
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DIST = REPO / "dist"
UBLOCK = REPO / "ublock-origin"
SHARED = ["shared/inject.js", "shared/sponsorblock-bridge.js", "shared/sponsorblock-background.js",
          "shared/client-hints.js", "shared/client-hints-rules.json", "README.md"]
LAYOUT = {
    "linux": SHARED + ["linux/youtube-tv-kiosk.sh", "linux/youtube-tv-adlog", "linux/youtube-tv.gamecontroller.amgp",
                       "suite/add_on.py", "suite/install.sh", "suite/stage.sh", "suite/steam-games.toml", "suite/youtube-tv-kiosk.desktop"],
    "windows": SHARED + ["windows/youtube-tv-kiosk.exe", "windows/youtube-tv-kiosk.cmd", "windows/youtube-tv-kiosk.ps1",
                         "windows/youtube-tv-adlog.cmd", "windows/youtube-tv-adlog.ps1", "windows/youtube-tv.gamecontroller.amgp",
                         "windows/launcher/youtube-tv-kiosk.cs", "windows/launcher/build-launcher.cmd",
                         "suite/add_on.py", "suite/install.ps1", "suite/stage.ps1", "suite/steam-games.toml",
                         "suite/steam-layouts/youtube-tv-kiosk/controller_xboxone.vdf"],
}
EXECUTABLE = {"youtube-tv-kiosk.sh", "youtube-tv-adlog", "install.sh"}


def run(*cmd, capture=True):
    out = subprocess.run(cmd, cwd=REPO, capture_output=capture, text=True, shell=(os.name == "nt" and cmd[0] == "npm"))
    if out.returncode:
        sys.exit(f"{' '.join(cmd)} failed:\n{(out.stderr or out.stdout or '').strip()}")
    return (out.stdout or "").strip()


def github_repo():
    url = run("git", "remote", "get-url", "origin")
    m = re.search(r"github\.com[:/](.+?)(?:\.git)?$", url)
    if not m:
        sys.exit(f"origin is not a GitHub repo: {url}")
    return m.group(1)


# The release is built from exactly what is on GitHub, so nothing local and unpushed ends up in it
def check_tree(repo, version):
    if not re.fullmatch(r"v\d+(\.\d+)+", version):
        sys.exit(f"{version} is not a version like v1.6")
    if run("git", "status", "--porcelain"):
        sys.exit("the working tree has uncommitted changes")
    run("git", "fetch", "--quiet", "origin")
    head, remote = run("git", "rev-parse", "HEAD"), run("git", "rev-parse", "origin/main")
    if head != remote:
        sys.exit("HEAD is not the same as origin/main, so push (or pull) first")
    if subprocess.run(["gh", "release", "view", version, "--repo", repo], capture_output=True).returncode == 0:
        sys.exit(f"{version} is already released")
    return head


def build_launcher():
    exe = REPO / "windows/youtube-tv-kiosk.exe"
    if os.name == "nt":
        run("cmd", "/c", str(REPO / "windows/launcher/build-launcher.cmd"))
    elif not exe.exists() or exe.stat().st_mtime < (REPO / "windows/launcher/youtube-tv-kiosk.cs").stat().st_mtime:
        sys.exit("build windows/youtube-tv-kiosk.exe on Windows first (windows/launcher/build-launcher.cmd)")


# uBlock Origin is not in git, so the copy in the last release is used unless a newer one sits in ublock-origin/
def fetch_ublock(repo):
    if (UBLOCK / "manifest.json").exists():
        return
    with tempfile.TemporaryDirectory() as tmp:
        run("gh", "release", "download", "--repo", repo, "--pattern", "youtube-tv-kiosk-windows.zip", "--dir", tmp)
        with zipfile.ZipFile(Path(tmp) / "youtube-tv-kiosk-windows.zip") as z:
            prefix = "youtube-tv-kiosk-windows/ublock-origin/"
            for name in z.namelist():
                if name.startswith(prefix) and not name.endswith("/"):
                    dest = UBLOCK / name[len(prefix):]
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    dest.write_bytes(z.read(name))
    print(f"uBlock Origin {ublock_version()} taken from the last release")


def ublock_version():
    return json.loads((UBLOCK / "manifest.json").read_text(encoding="utf-8"))["version"]


def add(z, name, data, mode, stamp):
    info = zipfile.ZipInfo(name, date_time=stamp)
    info.create_system = 3  # unix, so the Linux scripts keep their executable bit
    info.external_attr = mode << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    z.writestr(info, data)


def build_zips(stamp):
    DIST.mkdir(exist_ok=True)
    out = {}
    for platform, files in LAYOUT.items():
        top = f"youtube-tv-kiosk-{platform}/"
        dest = DIST / f"youtube-tv-kiosk-{platform}.zip"
        with zipfile.ZipFile(dest, "w") as z:
            add(z, top, b"", 0o40755, stamp)
            add(z, top + "ublock-origin/", b"", 0o40755, stamp)
            for path in sorted(UBLOCK.rglob("*")):
                rel = path.relative_to(UBLOCK).as_posix()
                if path.is_dir():
                    add(z, f"{top}ublock-origin/{rel}/", b"", 0o40755, stamp)
                else:
                    add(z, f"{top}ublock-origin/{rel}", path.read_bytes(), 0o100644, stamp)
            for rel in files:
                src = REPO / rel
                # The suite add-on keeps its folder, since the suite copies it whole
                inner = rel if rel.startswith("suite/") else "launcher/" + src.name if rel.startswith("windows/launcher/") else src.name
                add(z, top + inner, src.read_bytes(), 0o100755 if src.name in EXECUTABLE else 0o100644, stamp)
        out[dest.name] = hashlib.sha256(dest.read_bytes()).hexdigest()
        print(f"{dest.name}  {dest.stat().st_size} bytes  sha256 {out[dest.name]}")
    return out


def main():
    p = argparse.ArgumentParser(description="build and publish a youtube-tv-kiosk release")
    p.add_argument("version", help="tag like v1.6")
    p.add_argument("--notes", required=True, type=Path, help="markdown with this release's changes")
    p.add_argument("--dry-run", action="store_true", help="build the zips and notes but publish nothing")
    p.add_argument("--skip-tests", action="store_true", help="leave out npm test")
    args = p.parse_args()
    repo = github_repo()
    head = check_tree(repo, args.version)
    if not args.skip_tests:
        run("npm", "test")
        print("npm test passed")
    build_launcher()
    fetch_ublock(repo)
    when = run("git", "show", "-s", "--format=%cd", "--date=format:%Y %m %d", "HEAD")
    sums = build_zips(tuple(int(x) for x in when.split()) + (0, 0, 0))
    notes = args.notes.read_text(encoding="utf-8").rstrip() + "\n\n"
    notes += f"Includes uBlock Origin {ublock_version()} (GPLv3, license included).\n\n"
    notes += "".join(f"SHA256 ({name}): `{digest}`\n" for name, digest in sums.items())
    final = DIST / f"notes-{args.version}.md"
    final.write_text(notes, encoding="utf-8")
    print(f"notes in {final}")
    if args.dry_run:
        print("dry run, so nothing was published")
        return
    run("gh", "release", "create", args.version, *[str(DIST / n) for n in sums], "--repo", repo, "--target", head,
        "--title", args.version, "--notes-file", str(final), "--latest")
    # Checks what GitHub now serves against what was built
    with tempfile.TemporaryDirectory() as tmp:
        run("gh", "release", "download", args.version, "--repo", repo, "--dir", tmp)
        for name, digest in sums.items():
            if hashlib.sha256((Path(tmp) / name).read_bytes()).hexdigest() != digest:
                sys.exit(f"{name} on GitHub does not match the build")
    print(f"published {args.version}: https://github.com/{repo}/releases/tag/{args.version}")


if __name__ == "__main__":
    main()
