# Source alongside signing.sh. Only update-enabled builds need Sparkle.
# Pin the official SPM binary artifact using the checksum in the release's Package.swift.
KEYDISH_SPARKLE_VERSION=2.11.2
KEYDISH_SPARKLE_SHA256=0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68

keydish_sparkle_tools() (
    umask 077
    local root cache stage zip actual
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
    cache="$root/build/sparkle/$KEYDISH_SPARKLE_VERSION"
    [[ ! -L "$root/build" && ! -L "$root/build/sparkle" && ! -L "$cache" ]] || exit 1
    mkdir -p "$cache" || exit 1
    stage="$(mktemp -d "$cache/.fetch.XXXXXXXX")" || exit 1
    trap 'rm -rf "$stage"' EXIT
    zip="$cache/sparkle.zip"
    if [[ -e "$zip" || -L "$zip" ]]; then
        [[ -f "$zip" && ! -L "$zip" ]] || exit 1
        cp "$zip" "$stage/sparkle.zip" || exit 1
    else
        /usr/bin/curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            --retry 2 --connect-timeout 15 --max-time 180 -o "$stage/sparkle.zip" \
            "https://github.com/sparkle-project/Sparkle/releases/download/$KEYDISH_SPARKLE_VERSION/Sparkle-for-Swift-Package-Manager.zip" || exit 1
    fi
    actual="$(/usr/bin/shasum -a 256 < "$stage/sparkle.zip")" || exit 1
    if [[ "${actual%% *}" != "$KEYDISH_SPARKLE_SHA256" ]]; then
        echo "Sparkle $KEYDISH_SPARKLE_VERSION checksum mismatch. Refusing to use the archive." >&2
        exit 1
    fi
    # Always extract the validated bytes anew. A previous tool or framework
    # in the cache might have been modified since its download.
    /usr/bin/ditto -x -k "$stage/sparkle.zip" "$stage/package" || exit 1
    [[ -x "$stage/package/bin/generate_keys" && -x "$stage/package/bin/sign_update" ]] || exit 1
    if [[ ! -e "$zip" ]]; then mv "$stage/sparkle.zip" "$zip" || exit 1; fi
    if [[ -e "$cache/package" || -L "$cache/package" ]]; then
        mv "$cache/package" "$stage/previous" || exit 1
    fi
    mv "$stage/package" "$cache/package" || exit 1
    printf '%s\n' "$cache/package/bin"
)

keydish_embed_sparkle() {
    local app="$1" package="$2" identity="$3" timestamp="$4"
    local framework="$app/Contents/Frameworks/Sparkle.framework" part
    mkdir -p "$app/Contents/Frameworks" || return 1
    /usr/bin/ditto "$package/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework" || return 1
    cp "$package/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE" || return 1
    # Sign from the inside out. Xcode re-signs these when exporting a
    # cloud-managed Developer ID build. Local Developer ID uses timestamps here.
    local sign=(/usr/bin/codesign --force --sign "$identity" --options runtime "$timestamp")
    for part in XPCServices/Installer.xpc Autoupdate Updater.app; do
        "${sign[@]}" "$framework/Versions/B/$part" || return 1
    done
    "${sign[@]}" --preserve-metadata=entitlements "$framework/Versions/B/XPCServices/Downloader.xpc" || return 1
    "${sign[@]}" "$framework"
}

keydish_verify_sparkle() {
    local app="$1" identity="$2" framework="$1/Contents/Frameworks/Sparkle.framework"
    local base="$framework/Versions/B" part
    # The notarization ticket is stapled to the outer app. All nested
    # components must have the same Developer ID team and secure timestamps.
    if [[ "$identity" == notarized ]]; then identity=developer-id; fi
    [[ -d "$framework" && ! -L "$framework" && ! -L "$base" &&
       -f "$app/Contents/Resources/Sparkle-LICENSE" &&
       "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$base/Resources/Info.plist")" == "$KEYDISH_SPARKLE_VERSION" ]] || return 1
    /usr/bin/codesign --verify --deep --strict "$app" || return 1
    for part in "$base/Autoupdate" "$base/Updater.app" "$base/XPCServices/Installer.xpc" \
                "$base/XPCServices/Downloader.xpc" "$framework"; do
        [[ -e "$part" && ! -L "$part" ]] || return 1
        keydish_verify_code "$part" "$identity" || return 1
        if [[ "$identity" == - ]]; then
            /usr/bin/codesign -dvv "$part" 2>&1 | /usr/bin/grep -Fx 'Signature=adhoc' >/dev/null || return 1
        fi
    done
}
