#!/bin/bash
# Copies the kiosk into a self extracting suite installer's payload: bundle.sh DEST
# uBlock Origin comes from the kiosk's release zip, or from KIOSK_ZIP
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dest=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -C "$root" --exclude=__pycache__ --exclude='test_*' --exclude='e2e_*' -cf - linux shared plugin | tar -C "$dest" -xf -
zip=${KIOSK_ZIP:-}
if [ -z "$zip" ]; then
    zip=$work/kiosk.zip
    gh release download --repo jsphgei-dot/youtube-tv-kiosk --pattern youtube-tv-kiosk-linux.zip --output "$zip" \
        || { echo "could not download the kiosk release for uBlock Origin (sign in with gh auth login or set KIOSK_ZIP)" >&2; exit 1; }
fi
unzip -q "$zip" "youtube-tv-kiosk-linux/ublock-origin/*" -d "$work/release"
cp -r "$work/release/youtube-tv-kiosk-linux/ublock-origin" "$dest/"
