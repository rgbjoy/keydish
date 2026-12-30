#!/bin/bash
# Exercise the actual installer in a disposable home. The fixture has no access
# to Keydish services, contains no credential logic and runs only a mock doctor.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
source ./signing.sh
identity="$(keydish_signer)"
[[ "$identity" != - ]] || { echo 'Installer tests require a local Apple Development identity.' >&2; exit 1; }
export KEYDISH_TEST_ID="$(/usr/bin/uuidgen)"
namespace="com.rgbjoy.keydish.tests.$KEYDISH_TEST_ID"
export SIGNING_HOME="$HOME"
stage="$(mktemp -d)"
cleanup() {
    local result=$?
    if [[ -x "$stage/fixture" ]]; then
        HOME="$SIGNING_HOME" "$stage/fixture" clear || { echo "Test cleanup pending in $stage" >&2; exit 1; }
    fi
    rm -rf "$stage"
    exit "$result"
}
trap cleanup EXIT

# Only identity discovery and UUID-scoped legacy queries need the actual
# Keychain search path. Every installer destination stays in the temporary home.
# No service or home override is exposed by the shipping installer.
for script in signing.sh install.sh; do
    sed -e "s/com\.rgbjoy\.keydish/$namespace/g" \
        -e "s/com\.rgbjoy\.agent-vault/$namespace.legacy/g" \
        -e 's|/usr/bin/security find-identity|HOME="$SIGNING_HOME" /usr/bin/security find-identity|' \
        -e 's|/usr/bin/swift - |HOME="$SIGNING_HOME" /usr/bin/swift - |' "$script" > "$stage/$script"
done
cp release.sh sparkle.sh update-config.sh Info.plist "$stage/"
chmod +x "$stage/install.sh"
cat > "$stage/mock.swift" <<'SWIFT'
import Foundation
import Security
let env = ProcessInfo.processInfo.environment
guard let id = env["KEYDISH_TEST_ID"], UUID(uuidString: id) != nil,
      SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(1) }
let args = Array(CommandLine.arguments.dropFirst())
if args == ["--no-prompt", "doctor"] {
    if env["FAIL_INSTALLED"] == "1" && CommandLine.arguments[0].hasSuffix("/.local/bin/keydish") {
        print("Simulated installed doctor failure")
        exit(42)
    }
    exit(0)
}
for service in [".legacy.v1", ".v2"] {
    let prefix = "com.rgbjoy.keydish.tests." + id + service
    for suffix in ["", ".settings"] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: prefix + suffix,
                                kSecAttrAccount as String: "fixture"]
        if args == ["clear"] {
            let code = SecItemDelete(q as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { exit(1) }
        } else if args == ["seed", service, suffix] {
            var item = q
            item[kSecValueData as String] = Data("disposable".utf8)
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { exit(1) }
            exit(0)
        }
    }
}
guard args == ["clear"] else { exit(1) }
SWIFT
/usr/bin/swiftc "$stage/mock.swift" -o "$stage/fixture"
/usr/bin/codesign --force --sign "$identity" --options runtime --timestamp=none \
    --identifier "$namespace.fixture" "$stage/fixture"

cd "$stage"
export HOME="$stage/isolated home"
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export KEYDISH_SIGN_IDENTITY="$identity"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
candidate="$stage/build/Keydish.app"
installed="$HOME/Applications/Keydish.app"
command_path="$HOME/.local/bin/keydish"
make_app() {
    local bundle="$1" version="$2" build="$3" signer="$4"
    local identifier="$namespace" executable=keydish
    if [[ "${5:-}" == agent-vault ]]; then identifier="$namespace.legacy"; executable=agent-vault; fi
    mkdir -p "$bundle/Contents/MacOS"
    cp Info.plist "$bundle/Contents/"
    /usr/bin/plutil -replace CFBundleIdentifier -string "$identifier" "$bundle/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleExecutable -string "$executable" "$bundle/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$version" "$bundle/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleVersion -string "$build" "$bundle/Contents/Info.plist"
    cp fixture "$bundle/Contents/MacOS/$executable"
    HOME="$SIGNING_HOME" /usr/bin/codesign --force --sign "$signer" --options runtime --timestamp=none \
        --identifier "$identifier" "$bundle"
}
expect_failure() {
    local message="$1" output
    shift
    if output="$("$@" 2>&1)"; then
        echo 'Expected installer or release check to refuse this operation.' >&2
        exit 1
    fi
    [[ "$output" == *"$message"* ]] || { echo "Expected $message, received $output" >&2; exit 1; }
}
assert_installed() {
    [[ "$(/usr/bin/plutil -extract CFBundleVersion raw "$installed/Contents/Info.plist")" == "$1" &&
        -L "$command_path" && "$command_path" -ef "$installed/Contents/MacOS/keydish" ]]
    /usr/bin/codesign --verify --strict "$installed"
}

make_app "$candidate" 1.0.0 9 "$identity"
expect_failure 'Developer ID Application' env KEYDISH_SIGN_IDENTITY=- /bin/bash ./install.sh --prebuilt "$candidate"
expect_failure 'Disposable builds' env KEYDISH_SIGN_IDENTITY=- /bin/bash ./install.sh
expect_failure '40-character' env KEYDISH_RELEASE_IDENTITY=- /bin/bash ./release.sh --check
expect_failure 'Usage:' /bin/bash ./release.sh
expect_failure 'Usage:' /bin/bash ./release.sh --cloud-submit-to-apple extra
expect_failure 'stable Apple Development' env KEYDISH_SIGN_IDENTITY=- /bin/bash ./release.sh --cloud-prepare
expect_failure 'cloud-prepare first' /bin/bash ./release.sh --cloud-package
expect_failure 'cloud-prepare first' /bin/bash ./release.sh --cloud-submit-to-apple
mkdir -p build/candidate
/usr/bin/ditto "$candidate" build/candidate/Keydish.app
expect_failure 'timestamped Keydish' /bin/bash ./release.sh --package
[[ ! -e build/release && ! -e "$installed" && ! -L "$command_path" ]]
mkdir "$HOME/Applications/.keydish-install.lock"
expect_failure 'Cannot acquire' /bin/bash ./install.sh
rmdir "$HOME/Applications/.keydish-install.lock"
ln -s /usr/bin/true "$command_path"
expect_failure 'different keydish shortcut' /bin/bash ./install.sh
[[ "$(readlink "$command_path")" == /usr/bin/true ]]
unlink "$command_path"
expect_failure 'Simulated installed' env FAIL_INSTALLED=1 /bin/bash ./install.sh
[[ ! -e "$installed" && ! -L "$command_path" ]]
/bin/bash ./install.sh >/dev/null
assert_installed 9
expect_failure 'already installed' /bin/bash ./install.sh
expect_failure 'newer Keydish' /bin/bash ./install.sh --upgrade
make_app "$candidate" 1.0.1 10 -
expect_failure 'local identity' /bin/bash ./install.sh --upgrade
make_app "$candidate" 1.0.1 10 "$identity"
/usr/bin/plutil -replace CFBundleVersion -string 11 "$candidate/Contents/Info.plist"
expect_failure 'local identity' /bin/bash ./install.sh --upgrade
assert_installed 9
make_app "$candidate" 1.0.1 10 "$identity"
expect_failure 'Simulated installed' env FAIL_INSTALLED=1 /bin/bash ./install.sh --upgrade
assert_installed 9
/bin/bash ./install.sh --upgrade >/dev/null
assert_installed 10
backups=("$HOME"/.local/share/keydish/backups/update.*/Keydish.app)
[[ ${#backups[@]} == 1 && "$(/usr/bin/plutil -extract CFBundleVersion raw "${backups[0]}/Contents/Info.plist")" == 9 ]]
make_app "$candidate" 1.0.0 9 "$identity"
expect_failure 'newer Keydish' /bin/bash ./install.sh --upgrade
assert_installed 10
make_app "$candidate" 4.2.0 8 "$identity"
expect_failure '1.x build 9' /bin/bash ./install.sh --upgrade
make_app "$candidate" 1.0.0 8 "$identity"
expect_failure '1.x build 9' /bin/bash ./install.sh --upgrade
assert_installed 10
echo 'Installer checks passed for install, signature rejection, rollback, backup, upgrade and downgrade refusal.'

mv "$installed" "$stage/finished.app"
make_app "$candidate" 1.0.0 9 "$identity"
for preview in 4.0.1:6 4.1.0:7 4.2.0:8; do
    make_app "$installed" "${preview%:*}" "${preview#*:}" "$identity"
    expect_failure 'Simulated installed' env FAIL_INSTALLED=1 /bin/bash ./install.sh --upgrade
    assert_installed "${preview#*:}"
    /bin/bash ./install.sh --upgrade >/dev/null
    assert_installed 9
    mv "$installed" "$stage/finished-${preview%:*}.app"
done
echo 'Signed 4.x previews upgraded to Keydish 1.0.0 and rolled back on failed checks.'

legacy="$HOME/Applications/Agent Vault.app"
make_app "$legacy" 1.0.0 9 "$identity"
expect_failure 'Expected Agent Vault' /bin/bash ./install.sh --upgrade-empty-v1
mv "$legacy" "$stage/renamed-keydish.app"
make_app "$legacy" 1.0.0 1 - agent-vault
ln -s "$legacy/Contents/MacOS/agent-vault" "$HOME/.local/bin/agent-vault"
for suffix in '' .settings; do
    HOME="$SIGNING_HOME" ./fixture seed .legacy.v1 "$suffix"
    expect_failure 'Previous entries or settings' /bin/bash ./install.sh --upgrade-empty-v1
    [[ -d "$legacy" && ! -e "$installed" && -L "$HOME/.local/bin/agent-vault" ]]
    HOME="$SIGNING_HOME" ./fixture clear
done
/bin/bash ./install.sh --upgrade-empty-v1 >/dev/null
assert_installed 9
[[ ! -e "$legacy" && ! -L "$HOME/.local/bin/agent-vault" ]]
echo 'Only an empty Agent Vault 1.0.0 with the legacy bundle identifier could migrate.'
mv "$installed" "$stage/finished-v1.app"
make_app "$installed" 2.0.0 2 -
expect_failure 'Keep the old client' /bin/bash ./install.sh --upgrade
for suffix in '' .settings; do
    HOME="$SIGNING_HOME" ./fixture seed .v2 "$suffix"
    expect_failure 'Previous entries or settings' /bin/bash ./install.sh --upgrade-empty-v2
    assert_installed 2
    HOME="$SIGNING_HOME" ./fixture clear
done
/bin/bash ./install.sh --upgrade-empty-v2 >/dev/null
assert_installed 9
echo 'Legacy v2 entries and settings each blocked replacement. An empty v2 upgrade passed.'
mv "$installed" "$stage/finished-v2.app"
make_app "$installed" 3.0.0 3 -
expect_failure 'Expected Keydish 2' /bin/bash ./install.sh --upgrade-empty-v2
assert_installed 3
/bin/bash ./install.sh --upgrade-empty-v3 >/dev/null
assert_installed 9
echo 'Legacy version checks and an empty v3 upgrade passed.'
