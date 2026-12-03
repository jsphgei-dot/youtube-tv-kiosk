# Sourced by the HTPC Suite installer, which provides FILES, SHARE, PLUGIN_ROOT, render, say, warn, gh_ready,
# release_file_ok and source_record
KIOSK_REPO=jsphgei-dot/youtube-tv-kiosk
KIOSK_URL=https://github.com/$KIOSK_REPO/releases/latest/download/youtube-tv-kiosk-linux.zip
kiosk_zip=${KIOSK_ZIP:-}
kiosk_tag=""
release=""
release_dir=""

# Finds the kiosk release from KIOSK_ZIP or gh for the private repo or a public download
fetch_kiosk_release() {
    [ -n "$release" ] && return 0
    [ -n "$release_dir" ] && return 1
    release_dir=$(mktemp -d)
    local zip=$release_dir/kiosk.zip
    if [ -n "$kiosk_zip" ]; then
        cp "$kiosk_zip" "$zip"
    elif gh_ready; then
        say "Downloading the latest YouTube TV kiosk release with gh"
        kiosk_tag=$(gh api "repos/$KIOSK_REPO/releases/latest" --jq .tag_name 2>/dev/null || true)
        if [ -n "$kiosk_tag" ]; then
            gh release download "$kiosk_tag" --repo "$KIOSK_REPO" --pattern "$(basename "$KIOSK_URL")" --output "$zip" >/dev/null 2>&1 || true
        fi
    else
        say "Downloading the latest YouTube TV kiosk release"
        curl -fsSL --proto '=https' "$KIOSK_URL" -o "$zip" 2>/dev/null || true
    fi
    if [ -z "$kiosk_zip" ] && [ -s "$zip" ] && ! release_file_ok "$KIOSK_REPO" "${kiosk_tag:-latest}" "$(basename "$KIOSK_URL")" "$zip"; then
        warn "the YouTube TV kiosk download didn't match its release, so it wasn't used"
        rm -f "$zip"
    fi
    if [ -s "$zip" ] && unzip -q "$zip" -d "$release_dir" && [ -d "$release_dir/youtube-tv-kiosk-linux" ]; then
        release=$release_dir/youtube-tv-kiosk-linux
        return 0
    fi
    warn "could not get the YouTube TV kiosk release (sign in with gh auth login or set KIOSK_ZIP to a file)"
    return 1
}

stage_plugin() {
    trap 'rm -rf "$release_dir"' EXIT
    local src=$PLUGIN_ROOT/..
    local dest=$FILES/youtube-tv-kiosk
    rm -rf "$dest.new"
    mkdir -p "$dest.new"
    local scripts js
    local record=""
    if [ -f "$src/linux/youtube-tv-kiosk.sh" ]; then
        say "Using the YouTube TV kiosk from $(cd "$src" && pwd)"
        scripts=$src/linux js=$src/shared/inject.js
        record=$(source_record "$src")
    elif fetch_kiosk_release; then
        scripts=$release js=$release/inject.js
        if [ -n "$kiosk_tag" ]; then record=$(printf '{"release": "%s"}' "$kiosk_tag"); fi
        # A saved copy of this plugin follows the release, and a checkout is never written to
        case "$PLUGIN_ROOT" in "$SHARE"/*) if [ -f "$release/kiosk_plugin.py" ]; then cp "$release/kiosk_plugin.py" "$PLUGIN_ROOT/"; fi ;; esac
    else
        warn "keeping the YouTube TV kiosk files from the last install, if any"
        rm -rf "$dest.new"
        return
    fi
    cp "$scripts/youtube-tv-kiosk.sh" "$scripts/youtube-tv.gamecontroller.amgp" "$js" "$dest.new/"
    render "$PLUGIN_ROOT/youtube-tv-kiosk.desktop" > "$dest.new/youtube-tv-kiosk.desktop"
    # Copies the extension files that this kiosk version ships and skips any it lacks
    local f
    for f in sponsorblock-bridge.js sponsorblock-background.js client-hints.js client-hints-rules.json; do
        if [ -f "$(dirname "$js")/$f" ]; then cp "$(dirname "$js")/$f" "$dest.new/"; fi
    done
    if [ -f "$scripts/youtube-tv-adlog" ]; then cp "$scripts/youtube-tv-adlog" "$dest.new/"; fi
    if [ -f "$src/ublock-origin/manifest.json" ]; then
        cp -r "$src/ublock-origin" "$dest.new/"
    elif [ -f "$dest/ublock-origin/manifest.json" ]; then
        mv "$dest/ublock-origin" "$dest.new/"
    elif fetch_kiosk_release; then
        cp -r "$release/ublock-origin" "$dest.new/"
    else
        warn "the kiosk will run without uBlock Origin"
    fi
    rm -rf "$dest"
    mv "$dest.new" "$dest"
    # The tray app checks this source for kiosk updates, and a zip of unknown version is never checked
    if [ -n "$record" ]; then echo "$record" > "$SHARE/kiosk-source.json"; else rm -f "$SHARE/kiosk-source.json"; fi
}
