# Brings in the kiosk's files. HTPC Suite's linux/install.sh sources this with its own functions and variables
# KIOSK_ZIP uses a downloaded release zip instead of the checkout or the latest release
KIOSK_REPO=jsphgei-dot/youtube-tv-kiosk
KIOSK_ASSET=youtube-tv-kiosk-linux.zip

gh_ready() { command -v gh >/dev/null && gh auth status >/dev/null 2>&1; }

# GitHub records a SHA-256 for each release file when it's uploaded, which a download has to match
kiosk_file_ok() {
    local path=latest want
    [ "$1" = latest ] || path=tags/$1
    if gh_ready; then
        want=$(gh api "repos/$KIOSK_REPO/releases/$path" --jq ".assets[] | select(.name == \"$KIOSK_ASSET\") | .digest" 2>/dev/null || true)
    else
        want=$(curl -fsSL --proto '=https' "https://api.github.com/repos/$KIOSK_REPO/releases/$path" 2>/dev/null |
            python3 -c 'import json, sys; print(next((a.get("digest") or "" for a in json.load(sys.stdin)["assets"] if a["name"] == sys.argv[1]), ""))' "$KIOSK_ASSET" 2>/dev/null || true)
    fi
    [ -n "$want" ] && [ "$want" = "sha256:$(sha256sum < "$2" | cut -c1-64)" ]
}

# Unpacks the release from KIOSK_ZIP, or gh for the private repo, or a public download, and sets kiosk_release
fetch_kiosk_release() {
    [ -n "${kiosk_release:-}" ] && return 0
    local zip
    kiosk_tmp=$(mktemp -d)
    # This runs in a subshell of the installer, so only this add-on's download is cleaned up
    trap 'rm -rf "$kiosk_tmp"' EXIT
    zip=$kiosk_tmp/kiosk.zip
    if [ -n "${KIOSK_ZIP:-}" ]; then
        cp "$KIOSK_ZIP" "$zip"
    elif gh_ready; then
        say "Downloading the latest YouTube TV kiosk release with gh"
        kiosk_tag=$(gh api "repos/$KIOSK_REPO/releases/latest" --jq .tag_name 2>/dev/null || true)
        if [ -n "$kiosk_tag" ]; then
            gh release download "$kiosk_tag" --repo "$KIOSK_REPO" --pattern "$KIOSK_ASSET" --output "$zip" >/dev/null 2>&1 || true
        fi
    else
        say "Downloading the latest YouTube TV kiosk release"
        curl -fsSL --proto '=https' "https://github.com/$KIOSK_REPO/releases/latest/download/$KIOSK_ASSET" -o "$zip" 2>/dev/null || true
    fi
    if [ -z "${KIOSK_ZIP:-}" ] && [ -s "$zip" ] && ! kiosk_file_ok "${kiosk_tag:-latest}" "$zip"; then
        warn "the YouTube TV kiosk download didn't match its release, so it wasn't used"
        rm -f "$zip"
    fi
    if [ -s "$zip" ] && unzip -q "$zip" -d "$kiosk_tmp" && [ -d "$kiosk_tmp/youtube-tv-kiosk-linux" ]; then
        kiosk_release=$kiosk_tmp/youtube-tv-kiosk-linux
        return 0
    fi
    warn "could not get the YouTube TV kiosk release (sign in with gh auth login or set KIOSK_ZIP)"
    return 1
}

stage_kiosk() {
    local add_on=$SHARE/add-ons/youtube-tv-kiosk dest=$FILES/youtube-tv-kiosk
    local src scripts js suite record="" file
    src=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8-sig")).get("repo") or "")' "$SHARE/kiosk-source.json" 2>/dev/null || true)
    if [ -z "${KIOSK_ZIP:-}" ] && [ -n "$src" ] && [ -f "$src/linux/youtube-tv-kiosk.sh" ]; then
        say "Using the YouTube TV kiosk from $src"
        scripts=$src/linux js=$src/shared suite=$src/suite
        record=$(source_record "$src")
    elif fetch_kiosk_release; then
        src="" scripts=$kiosk_release js=$kiosk_release suite=$kiosk_release/suite
        if [ -n "${kiosk_tag:-}" ]; then record=$(printf '{"release": "%s"}' "$kiosk_tag"); fi
    else
        return 1
    fi
    # The add-on updates itself first, and a source from before it existed leaves this copy in place
    if [ -f "$suite/stage.sh" ] && ! diff -rq -x __pycache__ "$suite" "$add_on" >/dev/null; then
        rm -rf "$add_on.new"
        cp -rL "$suite" "$add_on.new" && rm -rf "$add_on" && mv "$add_on.new" "$add_on" || return 1
        . "$add_on/stage.sh"
        return
    fi
    rm -rf "$dest.new"
    mkdir -p "$dest.new"
    cp "$scripts/youtube-tv-kiosk.sh" "$scripts/youtube-tv.gamecontroller.amgp" "$js/inject.js" "$dest.new/" || return 1
    render "$add_on/youtube-tv-kiosk.desktop" > "$dest.new/youtube-tv-kiosk.desktop" || return 1
    # Copies the extension files that this kiosk version ships and skips any it lacks
    for file in sponsorblock-bridge.js sponsorblock-background.js client-hints.js client-hints-rules.json; do
        if [ -f "$js/$file" ]; then cp "$js/$file" "$dest.new/" || return 1; fi
    done
    if [ -f "$scripts/youtube-tv-adlog" ]; then cp "$scripts/youtube-tv-adlog" "$dest.new/" || return 1; fi
    if [ -n "$src" ] && [ -f "$src/ublock-origin/manifest.json" ]; then
        cp -r "$src/ublock-origin" "$dest.new/"
    elif [ -n "$src" ] && [ -f "$dest/ublock-origin/manifest.json" ]; then
        cp -r "$dest/ublock-origin" "$dest.new/"
    elif fetch_kiosk_release; then
        cp -r "$kiosk_release/ublock-origin" "$dest.new/"
    else
        warn "the kiosk will run without uBlock Origin"
    fi
    rm -rf "$dest"
    mv "$dest.new" "$dest" || return 1
    # The tray app checks this source for kiosk updates, and a zip of unknown version is never checked
    if [ -n "$record" ]; then echo "$record" > "$SHARE/kiosk-source.json"; else rm -f "$SHARE/kiosk-source.json"; fi
}

stage_kiosk
