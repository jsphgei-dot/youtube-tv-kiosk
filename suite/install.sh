#!/bin/bash
# Adds the YouTube TV kiosk to HTPC Suite on this PC. Run it from a checkout or an unpacked release
# A suite from before add-ons keeps its own kiosk and uses this one after its next update
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
share=${XDG_DATA_HOME:-$HOME/.local/share}/htpc-suite
[ -f "$share/source.json" ] || { echo "Install HTPC Suite first" >&2; exit 1; }
dest=$share/add-ons/youtube-tv-kiosk
rm -rf "$dest.new"
mkdir -p "$dest.new"
cp -r "$here/." "$dest.new/"
rm -rf "$dest"
mv "$dest.new" "$dest"
# A checkout is recorded so updates follow it. An unpacked release isn't, so updates follow the releases
if top=$(git -C "$here" rev-parse --show-toplevel 2>/dev/null) && [ "$here" = "$top/suite" ]; then
    python3 -I - "$share/kiosk-source.json" "$top" <<'PY'
import json, sys
path, repo = sys.argv[1:]
try:
    old = json.load(open(path, encoding="utf-8-sig"))
except (OSError, ValueError):
    old = {}
if old.get("repo") != repo:
    json.dump({"repo": repo, "commit": ""}, open(path, "w", encoding="utf-8"))
PY
fi
if [ ! -f "$share/add_ons.py" ]; then
    echo "Added. This HTPC Suite is from before add-ons, so the add-on takes over at its next update"
    exit 0
fi
suite=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8-sig"))["repo"])' "$share/source.json")
exec bash "$suite/linux/install.sh" "$@"
