#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Tests/updates.sh
umask 077
stage="$(mktemp -d)"
export KEYDISH_TEST_ID="$(uuidgen)"
tool="$stage/fixture"
cleanup() {
    local result=$?
    if [[ -x "$tool" ]]; then "$tool" fixture clear || result=1; fi
    rm -rf "$stage"
    exit "$result"
}
trap cleanup EXIT
/usr/bin/swiftc -DKEYDISH_TESTS -DKEYDISH_CLIPBOARD_TESTS -DKEYDISH_AUTOMATIC_TESTS -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0 \
    Sources/{KeychainStore,Permissions,Command,Runner,Approval,Project,LocalKeys,Activity,ProtectedValue,Clipboard,AutomaticAccess,PermissionEditor,ActivityMonitor}.swift \
    Tests/{Fixture,Recovery,ClipboardTests,AutomaticTests,ActivityTests,EntryDetailsTests}.swift -o "$tool"
/usr/bin/codesign --force --sign - --options runtime --timestamp=none --identifier com.rgbjoy.keydish.fixture "$tool"
"$tool" fixture clipboard-tests
"$tool" fixture clear
for suite in entry-details-tests activity-tests automatic-tests; do
    "$tool" fixture "$suite"
    "$tool" fixture clear
done
"$tool" fixture policy-tests
"$tool" fixture store-check
"$tool" fixture missing-settings
if "$tool" --no-prompt doctor 2>/dev/null; then exit 1; else [[ $? == 5 ]]; fi
"$tool" fixture recover
"$tool" fixture clear
"$tool" fixture recovery-tests
"$tool" fixture clear
"$tool" fixture settings unattended
python3 Tests/integration.py "$tool"
python3 Tests/permissions.py "$tool"
python3 Tests/projects.py "$tool"
python3 Tests/hardening.py "$tool"
