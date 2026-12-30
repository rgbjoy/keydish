#!/bin/bash
# Install a local build or a verified public app. Never execute a legacy client.
set -euo pipefail
existing="$(command -v keydish || true)"
PATH=/usr/bin:/bin:/usr/sbin:/sbin
starting_dir="$PWD"
cd "$(dirname "$0")"
umask 077
source ./signing.sh
fail() { printf '%s\n' "$*" >&2; exit 1; }
version() { /usr/bin/plutil -extract "$2" raw "$1/Contents/Info.plist"; }
source_app="$PWD/build/Keydish.app"
if [[ ${1:-} == --prebuilt ]]; then
    [[ $# -ge 2 && -n "$2" ]] || fail 'Provide the path to the extracted Keydish.app after --prebuilt.'
    source_app="$2"
    if [[ "$source_app" != /* ]]; then source_app="$starting_dir/$source_app"; fi
    shift 2
    identity=notarized
    keydish_verify "$source_app" "$identity" ||
        fail "Expected a notarized Keydish Developer ID Application from team $KEYDISH_TEAM_ID."
else
    identity="$(keydish_signer)"
    [[ "$identity" != "-" ]] || fail 'Disposable builds can only run from the build folder.'
    keydish_verify "$source_app" "$identity" || fail 'Build Keydish with the selected local identity first.'
fi
personal="$HOME/Applications/Keydish.app"
installed="$personal"
if [[ -L "$personal" ]]; then
    [[ "$(readlink "$personal")" == /Applications/Keydish.app ]] || fail 'Unexpected app shortcut.'
    installed=/Applications/Keydish.app
fi
command_path="$HOME/.local/bin/keydish"
exe="$personal/Contents/MacOS/keydish"
[[ $# -le 1 ]] || fail 'Use one install option.'
mode="${1:-install}"
# Keydish's public numbering restarted after preview 4.2.0 (build 8). Its
# signed bundle identity, build sequence and v4 vault all stayed the same.
new_version="$(version "$source_app" CFBundleShortVersionString)"
new="$(version "$source_app" CFBundleVersion)"
[[ "$new_version" =~ ^1\.[0-9]+\.[0-9]+$ && "$new" =~ ^[1-9][0-9]*$ && "$new" -ge 9 ]] ||
    fail 'Expected Keydish 1.x build 9 or later.'
if [[ -L "$command_path" ]]; then
    [[ "$(readlink "$command_path")" == "$exe" ]] || fail 'A different keydish shortcut already exists.'
elif [[ -e "$command_path" ]]; then
    fail 'A different keydish command already exists.'
fi
[[ -z "$existing" || "$existing" == "$command_path" ]] || fail 'Another keydish command is already on PATH.'

# Serialize version checks and replacement. A concurrent directory move could
# otherwise put a second app inside the one being installed.
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
lock="$(dirname "$installed")/.keydish-install.lock"
mkdir "$lock" 2>/dev/null || fail "Cannot acquire $lock. Check for another installer or a permissions problem."
trap 'rmdir "$lock"' EXIT
previous=''
legacy_service=''
case "$mode" in
    install) ;;
    --upgrade)
        previous="$installed"
        old_version="$(version "$previous" CFBundleShortVersionString)"
        case "$old_version" in
            2.*|3.*) fail 'Keep the old client for data recovery. Only an empty vault can use --upgrade-empty-v2 or --upgrade-empty-v3.' ;;
        esac
        keydish_verify "$previous" "$identity" ||
            fail 'The installed app must match the local certificate or the same notarized Developer ID team. Keep the existing client for recovery.'
        old="$(version "$previous" CFBundleVersion)"
        [[ "$old" =~ ^[1-9][0-9]*$ &&
           ( ( "$old_version" =~ ^4\.[0-9]+\.[0-9]+$ && "$old" -lt 9 ) ||
             ( "$old_version" =~ ^1\.[0-9]+\.[0-9]+$ && "$old" -ge 9 ) ) ]] ||
            fail 'Expected an installed Keydish 4.x preview or 1.x release.'
        [[ "$new" -gt "$old" ]] || fail 'Expected a newer Keydish build.'
        ;;
    --upgrade-empty-v2|--upgrade-empty-v3)
        previous="$installed"
        major="${mode##*-v}"
        keydish_verify "$previous" - || fail 'Expected an intact Keydish build.'
        [[ "$(version "$previous" CFBundleShortVersionString)" == "$major".* ]] || fail "Expected Keydish $major."
        legacy_service="com.rgbjoy.keydish.v$major"
        ;;
    --upgrade-empty-v1)
        previous="$HOME/Applications/Agent Vault.app"
        [[ -d "$previous" && ! -L "$previous" &&
           "$(version "$previous" CFBundleIdentifier)" == com.rgbjoy.agent-vault &&
           "$(version "$previous" CFBundleShortVersionString)" == 1.0.0 ]] || fail 'Expected Agent Vault 1.0.0.'
        /usr/bin/codesign --verify --strict "$previous"
        legacy_service=com.rgbjoy.agent-vault.v1
        ;;
    *) fail 'Usage: ./install.sh [--prebuilt PATH/Keydish.app] [--upgrade | --upgrade-empty-v1 | --upgrade-empty-v2 | --upgrade-empty-v3]' ;;
esac
if [[ "$previous" != "$installed" ]]; then
    [[ ! -e "$installed" && ! -L "$installed" ]] || fail 'Keydish is already installed. No files changed.'
fi

work="$(mktemp -d "$(dirname "$installed")/.keydish.XXXXXXXX")"
backup=''
linked=0
moved=0
done_install=0
finish() {
    local result=$?
    trap 'rmdir "$lock"' EXIT
    if [[ $done_install == 0 ]]; then
        if [[ $linked == 1 && -L "$command_path" && "$(readlink "$command_path")" == "$exe" ]]; then
            unlink "$command_path"
        fi
        if [[ $moved == 1 ]]; then mv "$installed" "$work/failed.app"; fi
        if [[ -n "$backup" && -d "$backup" ]]; then mv "$backup" "$previous"; fi
    fi
    rm -rf "$work"
    rmdir "$lock"
    trap - EXIT
    exit "$result"
}
trap finish EXIT
/usr/bin/ditto "$source_app" "$work/new.app"
keydish_verify "$work/new.app" "$identity"
[[ "$(version "$work/new.app" CFBundleShortVersionString)" == "$new_version" &&
   "$(version "$work/new.app" CFBundleVersion)" == "$new" ]] || fail 'Build changed during staging.'
"$work/new.app/Contents/MacOS/keydish" --no-prompt doctor >/dev/null
if [[ -n "$previous" ]]; then
    # Check running executables. Desktop helpers can keep a read-only file handle open.
    binary="$previous/Contents/MacOS/$(version "$previous" CFBundleExecutable)"
    if [[ -n "$(/usr/sbin/lsof -t -a -d txt "$binary" 2>/dev/null)" ]]; then
        fail 'Quit the existing app before updating.'
    fi
    if [[ -n "$legacy_service" ]]; then
        /usr/bin/swift - "$legacy_service" <<'SWIFT'
import Foundation
import Security
guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(1) }
for suffix in ["", ".settings"] {
    let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:CommandLine.arguments[1] + suffix, kSecReturnAttributes as String:true]
    guard SecItemCopyMatching(q as CFDictionary, nil) == errSecItemNotFound else {
        print("Previous entries or settings exist or cannot be checked. Keep the old app and arrange separate credential recovery before switching.")
        exit(1)
    }
}
SWIFT
    fi
    root="$HOME/.local/share/keydish/backups"
    mkdir -p "$root"
    directory="$(mktemp -d "$root/update.XXXXXXXX")"
    backup="$directory/$(basename "$previous")"
    mv "$previous" "$backup"
fi
mv "$work/new.app" "$installed"
moved=1
keydish_verify "$installed" "$identity"
if [[ ! -L "$command_path" ]]; then ln -s "$exe" "$command_path"; linked=1; fi
[[ "$command_path" -ef "$installed/Contents/MacOS/keydish" ]] || fail 'Unexpected command path.'
"$command_path" --no-prompt doctor
done_install=1
printf 'Installed %s\n' "$installed"
if [[ -n "$backup" ]]; then printf 'Previous build saved at %s\n' "$backup"; fi
if [[ "$mode" == --upgrade-empty-v1 && -L "$HOME/.local/bin/agent-vault" &&
      "$(readlink "$HOME/.local/bin/agent-vault")" == "$previous/Contents/MacOS/agent-vault" ]]; then
    unlink "$HOME/.local/bin/agent-vault"
fi
