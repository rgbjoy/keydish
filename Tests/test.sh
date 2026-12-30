#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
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
/usr/bin/swiftc -DKEYDISH_TESTS -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0 \
    Sources/{KeychainStore,Permissions,Command,Runner,Approval}.swift Tests/Fixture.swift -o "$tool"
/usr/bin/codesign --force --sign - --options runtime --timestamp=none --identifier com.rgbjoy.keydish.fixture "$tool"
"$tool" fixture policy-tests
"$tool" fixture settings unattended
python3 Tests/integration.py "$tool"
python3 Tests/permissions.py "$tool"
