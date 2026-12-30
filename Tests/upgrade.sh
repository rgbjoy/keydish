#!/bin/bash
# Optional argument is a trusted prior Keydish source snapshot with its own fixture.
# Both clients use a new test service and the same local signing certificate.
set -euo pipefail
umask 077
[[ $# -le 1 ]] || { echo 'Usage: ./Tests/upgrade.sh [older-keydish-source-directory]' >&2; exit 2; }
prior=""
if [[ $# == 1 ]]; then prior="$(cd "$1" && pwd -P)"; fi
cd "$(dirname "$0")/.."
source ./signing.sh
identity="$(keydish_signer)"
[[ "$identity" != "-" ]] || { echo "A local signing identity is required."; exit 1; }
export KEYDISH_TEST_ID="$(uuidgen)"
stage="$(mktemp -d)"
cleanup() {
    local result=$?
    if [[ -x "$stage/current" ]]; then "$stage/current" fixture clear || { echo "Cleanup pending in $stage"; exit 1; }; fi
    rm -rf "$stage"
    exit "$result"
}
trap cleanup EXIT
compile() {
    local root="$3" suite=("$3/Tests/Fixture.swift")
    if [[ -f "$root/Tests/Recovery.swift" ]]; then suite+=("$root/Tests/Recovery.swift"); fi
    /usr/bin/swiftc -DKEYDISH_TESTS -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0 "$2" \
        "$root"/Sources/{KeychainStore,Permissions,Command,Runner,Approval,Project,LocalKeys,Activity,ProtectedValue}.swift \
        "${suite[@]}" -o "$stage/$1"
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp=none \
        --identifier com.rgbjoy.keydish.test-upgrade "$stage/$1"
    /usr/bin/codesign --verify --strict "$stage/$1"
    /usr/bin/strings -a "$stage/$1" | /usr/bin/awk '
        $0 == "com.rgbjoy.keydish.tests." { test = 1 }
        $0 == "com.rgbjoy.keydish.v4" { production = 1 }
        END { exit !(test && !production) }
    ' || { echo "Could not verify test isolation." >&2; exit 1; }
}
legacy=0
if [[ -n "$prior" ]]; then
    old_version="$(plutil -extract CFBundleShortVersionString raw "$prior/Info.plist")"
    old_build="$(plutil -extract CFBundleVersion raw "$prior/Info.plist")"
    [[ "$(plutil -extract CFBundleIdentifier raw "$prior/Info.plist")" == com.rgbjoy.keydish &&
       "$old_build" =~ ^[1-9][0-9]*$ && "$old_build" -lt "$(plutil -extract CFBundleVersion raw Info.plist)" &&
       ( ( "$old_version" =~ ^4\.[0-9]+\.[0-9]+$ && "$old_build" -lt 9 ) ||
         ( "$old_version" =~ ^1\.[0-9]+\.[0-9]+$ && "$old_build" -ge 9 ) ) ]] ||
        { echo 'Expected a prior Keydish 4.x preview or 1.x release.' >&2; exit 1; }
    if [[ "$old_version" == 4.0.* ]]; then legacy=1; fi
    echo "Testing from $old_version build $old_build."
else
    echo "Same-source rebuild check. Pass a prior Keydish source directory to test an actual upgrade."
fi
compile old -Onone "${prior:-$PWD}"
compile new -O "$PWD"
if cmp -s "$stage/old" "$stage/new"; then exit 1; fi
tool="$stage/current"
command_args=(--stdin remembered -- /usr/bin/true)
requires_approval() {
    local status=0
    "$tool" --no-prompt check "${command_args[@]}" >/dev/null 2>&1 || status=$?
    [[ $status == 6 ]]
}
mv "$stage/old" "$tool"
"$tool" fixture settings unattended
"$tool" --no-prompt generate before >/dev/null
"$tool" --no-prompt generate guarded --access blocked >/dev/null
"$tool" --no-prompt generate spent --access once >/dev/null
"$tool" --no-prompt run --stdin spent -- /usr/bin/true
"$tool" fixture settings defaults
"$tool" --no-prompt generate signer --signing >/dev/null
"$tool" --no-prompt public-key signer > "$stage/public"
"$tool" --no-prompt generate remembered >/dev/null
"$tool" fixture remember remembered "${command_args[@]}"
"$tool" --no-prompt check "${command_args[@]}" >/dev/null
mv "$tool" "$stage/old"
mv "$stage/new" "$tool"
"$tool" --no-prompt run --stdin before -- /usr/bin/true
"$tool" fixture inspect-guarded guarded
"$tool" --no-prompt public-key signer | cmp -s - "$stage/public"
"$tool" --no-prompt permissions spent | grep -F 'Use: Used' >/dev/null
if [[ "$legacy" == 1 ]]; then requires_approval; fi
"$tool" fixture settings unattended
"$tool" --no-prompt generate after >/dev/null
"$tool" --no-prompt remove before --confirm
"$tool" fixture remember remembered "${command_args[@]}"
"$tool" --no-prompt check "${command_args[@]}" >/dev/null
mv "$tool" "$stage/new"
mv "$stage/old" "$tool"
if [[ "$legacy" == 1 ]]; then
    requires_approval
    echo "Old indefinite approvals and new expiring approvals required review across versions."
fi
"$tool" --no-prompt run --stdin after -- /usr/bin/true
"$tool" fixture inspect-guarded guarded
"$tool" --no-prompt public-key signer | cmp -s - "$stage/public"
"$tool" --no-prompt remove after --confirm
echo "Signed upgrade and rollback preserved availability, public key, spent state and guarded denial."
