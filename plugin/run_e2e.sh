#!/bin/bash
# Runs the suite's clean PC test with this plugin: HTPC_REPO=../htpc plugin/run_e2e.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
suite=${HTPC_REPO:-$root/../htpc}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
zip=${KIOSK_ZIP:-}
if [ -z "$zip" ]; then
    zip=$work/kiosk.zip
    gh release download --repo jsphgei-dot/youtube-tv-kiosk --pattern youtube-tv-kiosk-linux.zip --output "$zip"
fi
E2E_PLUGIN_REPO=$root E2E_PLUGIN_ZIP=$zip bash "$suite/linux/tests/e2e/run.sh"
