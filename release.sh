#!/bin/bash
# Only the two explicit submit commands upload the app. Nothing publishes a release.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
umask 077
source ./signing.sh
source ./sparkle.sh
source ./update-config.sh
# A release always targets the official channel. A normal ./build.sh stays offline.
export KEYDISH_UPDATES=1 KEYDISH_UPDATE_ACCESS=buyers KEYDISH_UPDATE_ORIGIN=https://keydish.app
fail() { printf '%s\n' "$*" >&2; exit 1; }
usage() {
    echo 'Usage: ./release.sh --check | --prepare | --submit-to-apple PROFILE | --package'
    echo 'Xcode cloud signing: ./release.sh --cloud-prepare | --cloud-submit-to-apple | --cloud-package'
    echo 'Only the submit commands upload the app to Apple for notarization.'
}
case "${1:-}" in
    --check|--prepare|--package|--cloud-prepare|--cloud-submit-to-apple|--cloud-package)
        [[ $# == 1 ]] || { usage >&2; exit 2; } ;;
    --submit-to-apple) [[ $# == 2 && "$2" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || { usage >&2; exit 2; } ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

/usr/bin/xcrun --find notarytool >/dev/null
/usr/bin/xcrun --find stapler >/dev/null
case "$1" in
    --check)
        keydish_signer developer-id >/dev/null
        echo "Developer ID Application identity and notarization tools available for team $KEYDISH_TEAM_ID."
        exit 0 ;;
    --prepare)
        ./build.sh --developer-id
        echo 'Signed candidate in build/candidate/Keydish.app. No archive was uploaded.'
        exit 0 ;;
esac

# Make a private copy and validate the actual bytes entering the archive.
stage="$(mktemp -d "$PWD/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Keydish.app"
candidate=build/candidate/Keydish.app
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Info.plist)"
number="$(/usr/bin/plutil -extract CFBundleVersion raw Info.plist)"
# The public version starts at 1.0.0, after the last preview (4.2.0, build 8).
# Sparkle orders updates by CFBundleVersion, which must continue increasing.
[[ "$version" =~ ^1\.[0-9]+\.[0-9]+$ && "$number" =~ ^[1-9][0-9]*$ && "$number" -ge 9 ]] ||
    fail 'Expected a Keydish 1.x release with build number 9 or later.'
archive="Keydish-$version-$number.zip"
cloud="$PWD/build/cloud/Keydish-$version-$number"

check_contents() {
    cp Info.plist "$stage/expected.plist"
    keydish_update_config "$stage/expected.plist"
    cmp -s "$stage/expected.plist" "$1/Contents/Info.plist" || fail 'Build metadata changed. Prepare a new candidate.'
    cmp -s LICENSE "$1/Contents/Resources/LICENSE" || fail 'The MIT license is missing or changed.'
    keydish_verify_sparkle "$1" "${2:-developer-id}" || fail 'Sparkle signature or framework check failed.'
}

cloud_export() {
    local options="$stage/options.plist"
    plutil -create xml1 "$options"
    plutil -insert method -string developer-id "$options"
    plutil -insert signingStyle -string automatic "$options"
    plutil -insert teamID -string "$KEYDISH_TEAM_ID" "$options"
    plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
    plutil -insert destination -string "$1" "$options"
    xcodebuild -exportArchive -archivePath "$2/Keydish.xcarchive" -exportOptionsPlist "$options" \
        -exportPath "$2/$1" -allowProvisioningUpdates
}

# Wrap the normal, manually built Swift app in an Xcode archive. Xcode can
# then use the team's cloud-managed Developer ID without a local private key.
if [[ "$1" == --cloud-prepare ]]; then
    [[ ! -e "$cloud" ]] || fail "An archive already exists at $cloud. Keep it for notarization or use a new build number."
    identity="$(keydish_signer)"
    [[ "$identity" != - ]] || fail 'Cloud signing requires a stable Apple Development identity.'
    ./build.sh
    bundle=build/Keydish.app
    keydish_verify "$bundle" "$identity"
    check_contents "$bundle" "$identity"
    details="$(codesign -dvv "$bundle" 2>&1)"
    grep -Fxq "TeamIdentifier=$KEYDISH_TEAM_ID" <<<"$details" || fail 'Wrong development team.'
    signer="$(awk -F= '/^Authority=/{print $2; exit}' <<<"$details")"
    xc="$stage/cloud/Keydish.xcarchive"
    mkdir -p "$xc/Products/Applications"
    ditto "$bundle" "$xc/Products/Applications/Keydish.app"
    metadata="$xc/Info.plist"
    plutil -create xml1 "$metadata"
    plutil -insert ArchiveVersion -integer 2 "$metadata"
    plutil -insert CreationDate -date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$metadata"
    plutil -insert Name -string Keydish "$metadata"
    plutil -insert SchemeName -string Keydish "$metadata"
    plutil -insert ApplicationProperties -dictionary "$metadata"
    plutil -insert ApplicationProperties.ApplicationPath -string Applications/Keydish.app "$metadata"
    plutil -insert ApplicationProperties.Architectures -json '["arm64"]' "$metadata"
    plutil -insert ApplicationProperties.CFBundleIdentifier -string com.rgbjoy.keydish "$metadata"
    plutil -insert ApplicationProperties.CFBundleShortVersionString -string "$version" "$metadata"
    plutil -insert ApplicationProperties.CFBundleVersion -string "$number" "$metadata"
    plutil -insert ApplicationProperties.SigningIdentity -string "$signer" "$metadata"
    plutil -insert ApplicationProperties.Team -string "$KEYDISH_TEAM_ID" "$metadata"
    plutil -insert ApplicationProperties.IconPaths -json '["Applications/Keydish.app/Contents/Resources/Keydish.icns"]' "$metadata"
    cloud_export export "$stage/cloud"
    keydish_verify "$stage/cloud/export/Keydish.app" developer-id
    check_contents "$stage/cloud/export/Keydish.app"
    mkdir -p build/cloud
    mv "$stage/cloud" "$cloud"
    echo "Verified Developer ID app in $cloud/export. No app uploaded."
    exit 0
fi
if [[ "$1" == --cloud-* ]]; then
    candidate="$cloud/export/Keydish.app"
    xc="$cloud/Keydish.xcarchive"
    [[ -d "$xc" && ! -L "$xc" ]] || fail 'Run ./release.sh --cloud-prepare first.'
fi
[[ -d "$candidate" && ! -L "$candidate" ]] || fail 'Prepare the candidate first.'
if [[ "$1" == --cloud-package ]]; then
    # Use the precise submission that Apple accepted, including its stapled ticket.
    xcodebuild -exportNotarizedApp -archivePath "$xc" -exportPath "$stage/notarized"
    keydish_verify "$candidate" developer-id
    ditto "$stage/notarized/Keydish.app" "$app"
    code_hash() { codesign -dvvv "$1" 2>&1 | awk -F= '/^CDHash=/{print $2}'; }
    prior="$(code_hash "$candidate")"
    [[ -n "$prior" && "$(code_hash "$app")" == "$prior" ]] || fail 'Apple returned a different signed build.'
else
    ditto "$candidate" "$app"
fi
keydish_verify "$app" developer-id || fail 'Expected a timestamped Keydish Developer ID Application build.'
check_contents "$app"
if [[ "$1" == --cloud-submit-to-apple ]]; then
    [[ ! -e "$xc/Submissions" ]] || fail 'Submission already recorded. Check its status before retrying.'
    original="$xc/Products/Applications/Keydish.app"
    identity="$(keydish_signer)"
    [[ "$identity" != - ]] || fail 'Expected an Apple Development signature.'
    keydish_verify "$original" "$identity"
    check_contents "$original" "$identity"
    echo "Submitting Keydish $version ($number) to Apple for notarization."
    cloud_export upload "$cloud"
    echo 'Uploaded to Apple. Run ./release.sh --cloud-package once processing finishes.'
    exit 0
fi
if [[ "$1" == --submit-to-apple ]]; then
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/request.zip"
    echo "Submitting Keydish $version ($number) to Apple for notarization."
    submission=0
    /usr/bin/xcrun notarytool submit "$stage/request.zip" --keychain-profile "$2" \
        --wait --output-format plist > "$stage/result.plist" || submission=$?
    id="$(/usr/bin/plutil -extract id raw "$stage/result.plist")" ||
        fail 'No submission ID returned. Check the Apple account history before retrying.'
    printf 'Apple submission %s. Review its notarization log.\n' "$id"
    status="$(/usr/bin/plutil -extract status raw "$stage/result.plist")"
    [[ "$submission" == 0 && "$status" == Accepted ]] || fail "Notarization status is $status. Do not package this build."
    echo 'Apple accepted this build.'
    exit 0
fi

# Apple's ticket is bound to the signed app. Require it even if an earlier
# submission succeeded, and check the final ZIP after extraction.
verify_distribution() {
    /usr/bin/xcrun stapler validate "$1"
    keydish_verify "$1" notarized || fail 'The signature, notarization or Gatekeeper assessment failed.'
    check_contents "$1"
    /usr/bin/syspolicy_check distribution "$1"
}
if [[ "$1" != --cloud-package ]]; then /usr/bin/xcrun stapler staple "$app"; fi
verify_distribution "$app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$archive"
/usr/bin/ditto -x -k "$stage/$archive" "$stage/extracted"
verify_distribution "$stage/extracted/Keydish.app"
./scripts/sign-update.sh "$stage/$archive"
mkdir -p build/release
(cd "$stage" && /usr/bin/shasum -a 256 "$archive" > "$archive.sha256")
mv "$stage/$archive" "$stage/$archive.sha256" "$stage/${archive%.zip}.appcast.xml" build/release/
echo "Verified build/release/$archive, its SHA-256 checksum and the signed Sparkle feed. Nothing published."
