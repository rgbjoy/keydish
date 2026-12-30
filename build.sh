#!/bin/bash
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
umask 077
source ./signing.sh
destination=build
timestamp=--timestamp=none
if [[ $# == 1 && "$1" == --developer-id ]]; then
    identity="$(keydish_signer developer-id)"
    destination=build/candidate
    timestamp=--timestamp
elif [[ $# == 0 ]]; then
    identity="$(keydish_signer)"
else
    echo 'Usage: ./build.sh [--developer-id]' >&2
    exit 2
fi
stage="$(mktemp -d "$PWD/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Keydish.app"
# Keep the enclosing stage private. The bundle itself must stay usable when
# copied into the shared Applications folder, including for test builds.
umask 022
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/Info.plist"
cp LICENSE "$bundle/Contents/Resources/LICENSE"
swiftflags=(-strict-concurrency=complete -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0 -O -whole-module-optimization)
case "${KEYDISH_UPDATES:-0}" in
    0) ;;
    1)
        if [[ "$identity" == - ]]; then
            echo 'Sparkle needs an Apple signing identity for hardened library validation. Use KEYDISH_UPDATES=0 for ad hoc builds.' >&2
            exit 1
        fi
        source ./sparkle.sh
        source ./update-config.sh
        keydish_update_config "$bundle/Contents/Info.plist"
        tools="$(keydish_sparkle_tools)"
        package="${tools%/bin}"
        swiftflags+=(-DKEYDISH_UPDATES -F "$package/Sparkle.xcframework/macos-arm64_x86_64" \
            -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
        keydish_embed_sparkle "$bundle" "$package" "$identity" "$timestamp"
        ;;
    *) echo 'Set KEYDISH_UPDATES to 0 or 1.' >&2; exit 2 ;;
esac
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
# Let macOS mask the blue background once. actool also builds the legacy .icns.
icon="$(/usr/bin/plutil -extract CFBundleIconName raw Info.plist)"
/usr/bin/xcrun actool "$PWD/Artwork/$icon.icon" --app-icon "$icon" \
    --platform macosx --target-device mac --minimum-deployment-target 15.0 \
    --output-partial-info-plist "$stage/icon.plist" --output-format human-readable-text \
    --compile "$bundle/Contents/Resources"
/usr/bin/swiftc "${swiftflags[@]}" Sources/*.swift -o "$bundle/Contents/MacOS/keydish"
/usr/bin/codesign --force --sign "$identity" --options runtime "$timestamp" "$bundle"
chmod -R u=rwX,go=rX "$bundle"
keydish_verify "$bundle" "$identity"
if [[ "$timestamp" == --timestamp ]]; then
    keydish_verify "$bundle" developer-id
fi
if [[ "${KEYDISH_UPDATES:-0}" == 1 ]]; then
    keydish_verify_sparkle "$bundle" "$identity"
    if [[ "$timestamp" == --timestamp ]]; then keydish_verify_sparkle "$bundle" developer-id; fi
fi
umask 077
mkdir -p "$destination"
if [[ -d "$destination/Keydish.app" ]]; then
    mv "$destination/Keydish.app" "$stage/previous.app"
fi
mv "$bundle" "$destination/"
