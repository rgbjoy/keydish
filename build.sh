#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
stage="$(mktemp -d "$PWD/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Keydish.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$stage/AppIcon.iconset"
cp Info.plist "$bundle/Contents/Info.plist"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/swift AppIcon.swift "$stage/AppIcon.iconset"
/usr/bin/iconutil --convert icns --output "$bundle/Contents/Resources/AppIcon.icns" "$stage/AppIcon.iconset"
/usr/bin/swiftc -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0 -O -whole-module-optimization Sources/*.swift -o "$bundle/Contents/MacOS/keydish"
/usr/bin/codesign --force --sign - --options runtime --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict --verbose=2 "$bundle"
mkdir -p build
if [[ -d "build/Keydish.app" ]]; then
    mv "build/Keydish.app" "$stage/previous.app"
fi
mv "$bundle" build/
