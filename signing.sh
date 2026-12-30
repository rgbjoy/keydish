# Shared by build, release and install. The public identity is pinned in trusted
# source, never learned from a downloaded app or an environment variable.
readonly KEYDISH_TEAM_ID='75UY8KZ827'

keydish_signer() {
    local kind='Apple Development' fingerprint="${KEYDISH_SIGN_IDENTITY:-}"
    local setting=KEYDISH_SIGN_IDENTITY matches team=''
    if [[ "${1:-}" == developer-id ]]; then
        kind='Developer ID Application'
        fingerprint="${KEYDISH_RELEASE_IDENTITY:-}"
        setting=KEYDISH_RELEASE_IDENTITY
        team="$KEYDISH_TEAM_ID"
    elif [[ "$fingerprint" == - ]]; then
        printf '%s\n' -
        return
    fi
    if [[ -n "$fingerprint" && ! "$fingerprint" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "Set $setting to a 40-character $kind certificate fingerprint." >&2
        return 1
    fi
    matches="$(/usr/bin/security find-identity -v -p codesigning |
        /usr/bin/awk -v kind="$kind" -v team="$team" -v fp="$fingerprint" '
            index($0, "\"" kind ": ") && (!team || index($0, "(" team ")\"")) &&
            (!fp || toupper($2) == toupper(fp)) {print $2}')"
    if [[ -z "$matches" ]]; then
        echo "No matching $kind identity${team:+ for team $team}. Check the certificate, private key and $setting." >&2
        return 1
    elif [[ ! "$matches" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "Select one $kind identity${team:+ for team $team} by setting $setting to its certificate fingerprint." >&2
        return 1
    fi
    printf '%s\n' "$matches"
}

# A development build must match the exact local certificate. Developer ID
# renewals follow Apple's designated requirement within this one team.
keydish_verify_code() {
    local target="$1" identity="$2" requirement='always' details
    if [[ -n "${3:-}" ]]; then requirement="identifier \"$3\""; fi
    case "$identity" in
        developer-id|notarized)
            requirement+=' and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
            requirement+=' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
            requirement+=" and certificate leaf[subject.OU] = \"$KEYDISH_TEAM_ID\""
            if [[ "$identity" == notarized ]]; then requirement+=' and notarized'; fi
            ;;
        -) ;; # Only disposable builds and legacy empty-store checks.
        *)
            [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || return 1
            requirement+=" and anchor apple generic and certificate leaf = H\"$identity\""
            ;;
    esac
    /usr/bin/codesign --verify --strict -R="$requirement" "$target" || return 1
    details="$(LC_ALL=C /usr/bin/codesign -dvv "$target" 2>&1)" || return 1
    /usr/bin/grep -Eq '^CodeDirectory .*flags=.*\([^)]*runtime' <<<"$details" || return 1
    if [[ "$identity" == developer-id || "$identity" == notarized ]]; then
        /usr/bin/grep -q '^Timestamp=' <<<"$details" || return 1
    fi
}

keydish_verify() {
    local app="$1" identity="$2"
    [[ -d "$app" && ! -L "$app" && ! -L "$app/Contents" && ! -L "$app/Contents/MacOS" &&
       -f "$app/Contents/MacOS/keydish" && -x "$app/Contents/MacOS/keydish" &&
       ! -L "$app/Contents/MacOS/keydish" && ! -L "$app/Contents/Info.plist" ]] || return 1
    keydish_verify_code "$app" "$identity" com.rgbjoy.keydish || return 1
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == com.rgbjoy.keydish &&
       "$(/usr/bin/plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")" == keydish ]] || return 1
    if [[ "$identity" == notarized ]]; then
        /usr/sbin/spctl --assess --type execute --verbose "$app" || return 1
    fi
}
