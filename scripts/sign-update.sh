#!/bin/bash
# Sign the final notarized ZIP, then embed a separate signature in the feed.
# Serve the resulting XML byte-for-byte. Never regenerate it in the Worker.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
umask 077
fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# == 1 || $# == 2 ]] || fail 'Usage: ./scripts/sign-update.sh Keydish-VERSION-BUILD.zip [notes.txt]'
archive="$1"
notes="${2:-}"
[[ "$archive" == /* ]] || archive="$PWD/$archive"
[[ -z "$notes" || "$notes" == /* ]] || notes="$PWD/$notes"
[[ "$archive" == *.zip && -f "$archive" && ! -L "$archive" ]] || fail 'Expected a regular Keydish release ZIP.'
[[ -z "$notes" || ( -f "$notes" && ! -L "$notes" ) ]] || fail 'Expected a plain-text release notes file.'
output="${archive%.zip}.appcast.xml"
[[ ! -L "$output" && ! -d "$output" ]] || fail 'Unexpected appcast destination.'
cd "$(dirname "$0")/.."
source ./signing.sh
source ./sparkle.sh

# Validate and sign one immutable snapshot. Keep the previous feed intact if
# extraction, authorization, signing or either signature verification fails.
stage="$(mktemp -d "$(dirname "$archive")/.sparkle.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
zip="$stage/${archive##*/}"
cp "$archive" "$zip"
ditto -x -k "$zip" "$stage/extracted"
app="$stage/extracted/Keydish.app"
[[ -z "$(find "$stage/extracted" -mindepth 1 -maxdepth 1 ! -name Keydish.app -print)" ]] ||
    fail 'The archive must contain only Keydish.app.'
keydish_verify "$app" notarized || fail 'Expected a notarized Keydish build signed by the release team.'
keydish_verify_sparkle "$app" notarized || fail 'Expected the verified Sparkle framework and helpers.'
xcrun stapler validate "$app"

field() { plutil -extract "$1" raw -expect string "$app/Contents/Info.plist"; }
version="$(field CFBundleShortVersionString)"
build="$(field CFBundleVersion)"
minimum="$(field LSMinimumSystemVersion)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ &&
    "$minimum" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || fail 'Invalid release metadata.'
[[ "${archive##*/}" == "Keydish-$version-$build.zip" ]] || fail 'The ZIP name must match the app version and build.'
feed="$(field SUFeedURL)" || fail 'The app has no Sparkle feed.'
pattern='^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/appcast\.xml$'
[[ "$feed" =~ $pattern && ${#feed} -le 273 ]] ||
    fail 'Expected an HTTPS origin with the exact path /appcast.xml.'
public="$(field SUPublicEDKey)"
[[ "$public" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail 'Invalid Sparkle public key.'

tools="$(keydish_sparkle_tools)"
stored="$("$tools/generate_keys" --account keydish -p)"
[[ "$stored" == "$public" ]] ||
    fail 'The Keychain account keydish does not match the public key in this release.'
signature="$("$tools/sign_update" --account keydish -p "$zip")"
[[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || fail 'Unexpected Sparkle signature.'
"$tools/sign_update" --account keydish --verify "$zip" "$signature"

# The download handler supplies Content-Disposition with the .zip filename.
# The immutable, versioned URL must never point to a moving latest build.
xml="$stage/appcast.xml"
{
    cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Keydish</title>
    <sparkle:bundleIdentifier>com.rgbjoy.keydish</sparkle:bundleIdentifier>
    <item>
      <title>Keydish $version</title>
      <pubDate>$(date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <enclosure url="${feed%/appcast.xml}/api/download?version=$version" length="$(stat -f %z "$zip")" type="application/zip" sparkle:edSignature="$signature"/>
XML
    if [[ -n "$notes" ]]; then
        printf '      <description sparkle:format="plain-text">'
        sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$notes"
        printf '</description>\n'
    fi
    printf '    </item>\n  </channel>\n</rss>\n'
} > "$xml"
xmllint --nonet --noout "$xml"
"$tools/sign_update" --account keydish "$xml"
"$tools/sign_update" --account keydish --verify "$xml"
cmp -s "$zip" "$archive" || fail 'The release ZIP changed during signing.'
mv "$xml" "$output"
printf 'Verified Keydish %s (%s) and its signed appcast.\n%s\n' "$version" "$build" "$output"
