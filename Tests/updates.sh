#!/bin/bash
# Exercise the shipping configuration and request policy without Sparkle, an
# Apple signing identity, Keychain access or network requests.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
source ./update-config.sh

cp Info.plist "$stage/rejected.plist"
expect_rejection() {
    if KEYDISH_UPDATE_ORIGIN="$1" KEYDISH_UPDATE_ACCESS="$2" \
        keydish_update_config "$stage/rejected.plist" 2>/dev/null; then
        echo 'Unexpectedly accepted an invalid update configuration.' >&2
        exit 1
    fi
    cmp Info.plist "$stage/rejected.plist"
}
for origin in '' http://keydish.app https://keydish.app/ https://keydish.app:443 \
    https://user@keydish.app https://keydish.app/path 'https://keydish.app?query' \
    'https://keydish.app#fragment' https://-keydish.app https://localhost \
    "https://$(printf '%063d.' 1 2 3 4)app"; do
    expect_rejection "$origin" buyers
done
expect_rejection https://keydish.app ''
expect_rejection https://keydish.app private

cp Info.plist "$stage/buyers.plist"
KEYDISH_UPDATE_ORIGIN=https://keydish.app KEYDISH_UPDATE_ACCESS=buyers \
    keydish_update_config "$stage/buyers.plist"
cp Info.plist "$stage/public.plist"
KEYDISH_UPDATE_ORIGIN=https://updates.example.org KEYDISH_UPDATE_ACCESS=public \
    keydish_update_config "$stage/public.plist"

# swiftc requires distinct source basenames, even across directories.
cp Sources/Updates.swift "$stage/UpdateEndpoint.swift"
/usr/bin/swiftc -DKEYDISH_UPDATE_TESTS -swift-version 5 -enable-bare-slash-regex \
    -target arm64-apple-macosx15.0 "$stage/UpdateEndpoint.swift" Tests/Updates.swift -o "$stage/test"
"$stage/test" "$stage/buyers.plist" "$stage/public.plist"
