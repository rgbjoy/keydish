#!/bin/bash
# Only --interactive and --recheck ask for authentication.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source ./signing.sh

fail() { printf '%s\n' "$*" >&2; exit 1; }
confirm() {
    local reply
    printf '\n%s\nType yes to continue, anything else to stop. ' "$1"
    IFS= read -r reply && [[ "$reply" == yes ]] || fail 'Owner check stopped.'
}
usage='Usage: ./Tests/owner-check.sh --self-check | --signed-check | --window-check | --interactive | --recheck'
[[ $# == 1 ]] || fail "$usage"
identity=-
case "$1" in
    --self-check|--window-check) ;;
    --signed-check)
        identity="$(keydish_signer)"
        [[ "$identity" != - ]] || fail 'The signed check requires a local Apple Development identity.'
        ;;
    --interactive|--recheck)
        [[ -t 0 && -t 1 && -t 2 ]] || fail 'Run the owner check in a local interactive terminal.'
        printf 'Keydish Owner Check · disposable entries only\n'
        printf 'Quit installed copies of Keydish and keep your screen private. Use only the Owner Check project.\n'
        printf 'Leave Terminal open. Look here before responding to each prompt. Never enter or share any secrets.\n'
        printf 'You can stop with Control C in Terminal. Wait for cleanup. Full guide: docs/OWNER-CHECK.md\n'
        if [[ "$1" == --recheck ]]; then
            printf '\nThe test sets up a remembered command for one disposable item, owner-test.\n'
            printf 'Click Forget Command next to owner-test and authenticate once. No other action is needed.\n\n'
        fi
        confirm 'Start the disposable test and review the prompts yourself?'
        printf 'Building the temporary app. This may take a minute.\n'
        if ! identity="$(keydish_signer)"; then
            confirm 'No unique signing identity selected. Continue with a disposable ad hoc signature?'
            identity=-
        fi
        ;;
    *) fail "$usage" ;;
esac

stage="$(mktemp -d)"
KEYDISH_TEST_ID="$(/usr/bin/uuidgen)"
export KEYDISH_TEST_ID
bundle="$stage/Keydish Owner Check.app"
identifier="com.rgbjoy.keydish.owner-check.$KEYDISH_TEST_ID"
client="$bundle/Contents/MacOS/keydish"
fixture="$client"
ui=''
started=0
cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$ui" ]]; then
        kill "$ui" 2>/dev/null || true
        wait "$ui" 2>/dev/null || true
    fi
    if [[ $started == 1 ]]; then
        if ! "$fixture" fixture clear >/dev/null; then
            printf 'Cleanup failed. Retry only this disposable service with\nKEYDISH_TEST_ID=%q %q fixture clear\n' "$KEYDISH_TEST_ID" "$fixture" >&2
            exit 1
        fi
        printf 'Disposable Keychain records cleared.\n'
    fi
    rm -rf "$stage"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$stage/Owner Check/.git"
plist="$bundle/Contents/Info.plist"
cp Info.plist "$plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "$identifier" "$plist"
for field in CFBundleName CFBundleDisplayName; do
    /usr/bin/plutil -replace "$field" -string 'Keydish Owner Check' "$plist"
done
icon="$(/usr/bin/plutil -extract CFBundleIconName raw "$plist")"
/usr/bin/xcrun actool "$PWD/Artwork/$icon.icon" --app-icon "$icon" \
    --platform macosx --target-device mac --minimum-deployment-target 15.0 \
    --output-partial-info-plist "$stage/icon.plist" --output-format human-readable-text \
    --compile "$bundle/Contents/Resources" > "$stage/icon.log" 2>&1 || { cat "$stage/icon.log" >&2; exit 1; }
# Swift can encode short literals like KEYDISH_TEST_ID as inline instructions.
# Check the UUID suffix in source and the longer service prefix in each build.
/usr/bin/grep -F '"com.rgbjoy.keydish.tests." + ProcessInfo.processInfo.environment["KEYDISH_TEST_ID"]!' Sources/KeychainStore.swift >/dev/null ||
    fail 'Check the UUID-scoped test service in KeychainStore before running this build.'
flags=(-DKEYDISH_TESTS -DKEYDISH_OWNER_CHECK -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx15.0)
if [[ "$1" == --window-check ]]; then flags+=(-DKEYDISH_WINDOW_TESTS); fi
# Use a single client for the GUI, CLI and cleanup. The legacy Keychain can
# restrict deletion to the original executable even with matching signers.
/usr/bin/swiftc "${flags[@]}" -strict-concurrency=complete -O -whole-module-optimization \
    Sources/*.swift Tests/{Fixture,Recovery,WindowTests}.swift -o "$client" 2> "$stage/compiler.log" ||
    { cat "$stage/compiler.log" >&2; exit 1; }
requirement="identifier \"$identifier\""
if [[ "$identity" != - ]]; then
    requirement+=" and anchor apple generic and certificate leaf = H\"$identity\""
fi
/usr/bin/codesign --force --sign "$identity" --options runtime --timestamp=none --identifier "$identifier" "$bundle"
/usr/bin/codesign --verify --strict -R="$requirement" "$bundle"
/usr/bin/codesign -dv "$bundle" 2>&1 | /usr/bin/grep -E 'flags=.*runtime' >/dev/null
/usr/bin/strings -a "$client" | /usr/bin/awk '
    $0 == "com.rgbjoy.keydish.tests." { test = 1 }
    $0 == "com.rgbjoy.keydish.v4" { shipping = 1 }
    END { exit !(test && !shipping) }
' || fail 'Could not verify disposable service markers. No application was started.'
printf 'Built and verified the isolated hardened app with test fixture.\n'
if [[ "$1" == --self-check ]]; then
    printf 'Build check only. No application, fixture or owner prompt was started.\n'
    exit 0
fi

# Invoke this exact test executable directly so the GUI and CLI share the UUID.
# Keep all remembered calls in this shell, since consent is bound to its lifetime.
cd "$stage/Owner Check"
expect() {
    local expected="$1" actual=0
    shift
    "$client" "$@" >/dev/null 2>&1 || actual=$?
    [[ "$actual" == "$expected" ]] || fail "Unexpected status for ${*}. Expected $expected and got $actual."
}
run=(--stdin owner-test -- /usr/bin/true)
verify_forgotten() {
    # Require an actual saved policy change. A timeout, an expired grant or
    # merely dismissing the permissions editor is not evidence of revocation.
    "$client" --no-prompt permissions owner-test | grep -Fx 'Use: Needs approval' >/dev/null ||
        fail 'No saved revocation found.'
    expect 6 --no-prompt check "${run[@]}"
    expect 6 --no-prompt run "${run[@]}"
    "$fixture" fixture inspect-guarded owner-test
    printf 'Revocation verified. Preview and execution both require approval. Silent access to the value failed.\n'
}
wait_for_forget() {
    local deadline=$((SECONDS + 300))
    printf '\nIn Keydish Owner Check, click Forget Command under owner-test and authenticate.\n'
    printf 'No separate save or Terminal reply is needed. Verification runs automatically.\n'
    until "$client" --no-prompt permissions owner-test | grep -Fx 'Use: Needs approval' >/dev/null; do
        kill -0 "$ui" 2>/dev/null || fail 'The disposable window closed before revocation.'
        (( SECONDS < deadline )) || fail 'No saved revocation was observed within five minutes.'
        sleep 1
    done
    verify_forgotten
}
started=1
if [[ "$1" == --window-check ]]; then
    "$client" </dev/null
    exit 0
fi
expect 0 --no-prompt generate owner-test
if [[ "$1" == --recheck ]]; then
    "$fixture" fixture remember owner-test "${run[@]}"
    expect 0 --no-prompt check "${run[@]}"
    "$client" </dev/null >/dev/null 2>&1 &
    ui=$!
    wait_for_forget
    exit 0
fi
expect 0 --no-prompt generate owner-sign --signing
if [[ "$1" == --signed-check ]]; then
    # Use the optimized app's CLI for every request. The helper only sets up
    # disposable states and checks the hardware gate without allowing UI.
    "$client" --no-prompt doctor | /usr/bin/grep -E '^Touch ID (available|unavailable)$'
    expect 6 --no-prompt check "${run[@]}"
    expect 6 --no-prompt run "${run[@]}"
    expect 6 --no-prompt sign owner-sign --stdin </dev/null
    "$fixture" fixture inspect-guarded owner-test
    "$fixture" fixture inspect-guarded owner-sign
    "$fixture" fixture remember owner-test "${run[@]}"
    expect 0 --no-prompt run "${run[@]}"
    expect 6 --no-prompt check "${run[@]}" changed
    ( expect 6 --no-prompt check "${run[@]}"; : )
    "$fixture" fixture forget owner-test
    verify_forgotten
    "$fixture" fixture remember owner-test "${run[@]}"
    expect 0 --no-prompt check "${run[@]}"
    "$fixture" fixture settings paused
    expect 5 --no-prompt check "${run[@]}"
    "$fixture" fixture settings defaults
    expect 6 --no-prompt check "${run[@]}"
    "$fixture" fixture seed one
    expect 0 --no-prompt run --stdin one -- /usr/bin/true
    expect 5 --no-prompt run --stdin one -- /usr/bin/true
    "$fixture" fixture inspect-guarded one
    "$fixture" fixture owner-repair
    expect 5 --no-prompt has owner-test
    expect 0 --no-prompt public-key owner-sign
    "$fixture" fixture missing-settings
    expect 5 --no-prompt public-key owner-sign
    printf 'Signed app CLI checks passed for guarded storage, scoped grants, pause, spending and damage isolation. No human authentication was tested.\n'
    exit 0
fi
"$client" </dev/null >/dev/null 2>&1 &
ui=$!
confirm 'Does Keydish Owner Check show only owner-test and owner-sign in the Owner Check project?'
kill -0 "$ui" || fail 'The disposable window closed.'
expect 6 --no-prompt check "${run[@]}"
printf '\nFor each run, check /usr/bin/true, the Owner Check folder and stdin from owner-test.\n'
printf 'First choose Deny. Next approve once and cancel. Then approve once and authenticate. Then remember.\n'
confirm 'Ready for these four requests?'
printf '\nChoose Deny.\n'
expect 5 run "${run[@]}"
printf 'Choose Approve Once, then cancel macOS authentication.\n'
expect 5 run "${run[@]}"
expect 6 --no-prompt run "${run[@]}"
printf 'Choose Approve Once and authenticate.\n'
expect 0 run "${run[@]}"
expect 6 --no-prompt check "${run[@]}"
printf 'Choose Remember & Run and authenticate.\n'
expect 0 run "${run[@]}"
expect 0 --no-prompt run "${run[@]}"
expect 6 --no-prompt check "${run[@]}" changed
# A subshell is a different direct parent, even with identical arguments.
( expect 6 --no-prompt check "${run[@]}"; : )
wait_for_forget
printf 'Choose Remember & Run again and authenticate.\n'
expect 0 run "${run[@]}"
expect 0 --no-prompt check "${run[@]}"
confirm 'Replace owner-test in the app using Generate, then authenticate. Did replacement succeed?'
expect 6 --no-prompt check "${run[@]}"
printf 'Reveal owner-test only. Cancel once. Then reveal and wait 15 seconds. The test value must hide.\n'
printf 'Reveal again before each separate check: switch windows, put the Mac to sleep, then test locking the screen.\n'
confirm 'After cancellation, timeout, focus loss, sleep and lock, did the value always stay hidden on return?'
printf 'To check the full timer, type timer. To leave that check pending, type skip. '
IFS= read -r choice
case "$choice" in
    timer)
        printf 'Choose Remember & Run. Keep this script running for the full 15 minutes.\n'
        expect 0 run "${run[@]}"
        expect 0 --no-prompt run "${run[@]}"
        confirm 'After 15 minutes, does the app show that the remembered approval ended?'
        expect 6 --no-prompt run "${run[@]}"
        ;;
    skip) printf 'Full 15-minute expiry check pending.\n' ;;
    *) fail 'Owner check stopped.' ;;
esac

printf 'Keydish owner check\n' > "$stage/message"
expect 6 --no-prompt sign owner-sign --stdin < "$stage/message"
confirm 'Check owner-sign in Permissions. Are automatic signing and private-key reveal both unavailable?'
printf 'Deny the signing request.\n'
expect 5 sign owner-sign --stdin < "$stage/message"
printf 'Check the signing dialog against this digest, then approve and authenticate.\n'
/usr/bin/shasum -a 256 < "$stage/message"
"$client" --no-prompt public-key owner-sign 2>/dev/null | /usr/bin/base64 -D > "$stage/public"
"$client" sign owner-sign --stdin < "$stage/message" 2>/dev/null | /usr/bin/base64 -D > "$stage/signature"
cat "$stage/public" "$stage/signature" "$stage/message" | "$fixture" fixture verify >/dev/null 2>&1 ||
    fail 'Could not verify the signature against the test message.'
expect 6 --no-prompt sign owner-sign --stdin < "$stage/message"

confirm 'Ready to test a damaged index for owner-test? The signed value and owner-sign will stay in place.'
"$fixture" fixture owner-repair >/dev/null 2>&1
expect 5 --no-prompt has owner-test
expect 0 --no-prompt has owner-sign
confirm 'In the app, choose Review, then Repair. Cancel authentication. Is owner-test still blocked and owner-sign still listed?'
expect 5 --no-prompt has owner-test
confirm 'Choose Repair again and authenticate. Is owner-test back with its original rules?'
expect 0 --no-prompt has owner-test
expect 6 --no-prompt check "${run[@]}"

confirm 'Ready to remove only the disposable permissions and test owner recovery?'
"$fixture" fixture missing-settings >/dev/null 2>&1
expect 5 --no-prompt doctor
confirm 'Switch to the test app. Cancel recovery once, then recover with authentication. Is command access paused?'
expect 0 --no-prompt doctor
expect 5 --no-prompt list
confirm 'Verify both entries remain. Choose Resume Access without changing Settings. Did authentication succeed?'
expect 0 --no-prompt has owner-test
"$client" --no-prompt public-key owner-sign 2>/dev/null | /usr/bin/base64 -D | cmp -s - "$stage/public" ||
    fail 'The signing public key changed during recovery.'
expect 5 --no-prompt generate after-recovery
expect 5 --no-prompt add after-recovery --stdin < "$stage/message"
expect 6 --no-prompt check "${run[@]}"
printf 'Guided checks finished. Record the Mac, build, authentication method and observations in your release notes.\n'
