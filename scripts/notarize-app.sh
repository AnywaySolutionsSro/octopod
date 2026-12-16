#!/usr/bin/env bash
# Turns an ad hoc build of Octopod.app into a notarised, stapled local build: re-signs it
# with the Developer ID identity in the login keychain (scripts/sign-app.sh: hardened
# runtime, secure timestamp, the app's entitlements), submits it to the Apple notary
# service, staples the ticket, zips the stapled app and checks it with Gatekeeper.
# scripts/install.sh --notarized runs it. It is not a release: it publishes nothing and
# leaves the bundle's Info.plist (version, Sparkle feed and key) exactly as built.
#
#   scripts/notarize-app.sh --check                 only resolve the identity and the profile
#   scripts/notarize-app.sh <Octopod.app> <out.zip> sign, notarise, staple, zip, verify
#
# Inputs:
#   MC_SIGN_IDENTITY    the codesign identity. Unset: the one "Developer ID Application"
#                       identity that `security find-identity -v -p codesigning` lists.
#   MC_NOTARY_PROFILE   the notarytool keychain profile (xcrun notarytool store-credentials),
#                       default octopod-notary. Only its name is ever passed or printed.
#   APPLE_TEAM_ID       optional; if unset, taken from the identity's "(TEAMID)" suffix, and
#                       sign-app.sh then checks that every signature carries it.
set -euo pipefail
set +x
umask 022

readonly DEFAULT_PROFILE="octopod-notary"
readonly PROFILE_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
readonly TEAM_RE='\(([A-Z0-9]{10})\)$'
readonly IDENTITY_LINE_RE='^ *[0-9]+\) ([0-9A-F]{40}) "(Developer ID Application: .*)"$'
readonly MAX_ISSUES=50

log() { printf 'notarize: %s\n' "$*"; }
fail() { printf 'notarize: FAILED, %s\n' "$*" >&2; exit 1; }

# Paths on the command line are relative to where the script was started.
readonly CALLER_DIR="$PWD"
cd "$(dirname "$0")/.."
readonly REPO_DIR="$PWD"

identity=""
identity_name=""
profile="${MC_NOTARY_PROFILE:-$DEFAULT_PROFILE}"
work=""
cleanup() { if [[ -n "$work" ]]; then rm -rf "$work"; fi; }
trap cleanup EXIT

setup_hint() {
    cat >&2 <<'EOF'
notarize: set up, once, on this Mac:
  1. A "Developer ID Application: <name> (<TEAMID>)" certificate with its private key in
     the login keychain (Xcode > Settings > Accounts > Manage Certificates, or import the
     .p12). Check: security find-identity -v -p codesigning
  2. A notarytool keychain profile (it asks for the app-specific password itself):
     xcrun notarytool store-credentials octopod-notary --apple-id <apple id> --team-id <TEAMID>
  Or set MC_SIGN_IDENTITY to the identity and MC_NOTARY_PROFILE to another profile name.
EOF
}

# Sets identity (what codesign gets) and identity_name (what is printed).
resolve_identity() {
    if [[ -n "${MC_SIGN_IDENTITY:-}" ]]; then
        [[ "$MC_SIGN_IDENTITY" != "-" ]] || fail "MC_SIGN_IDENTITY=- is ad hoc; a notarised build needs a Developer ID identity"
        identity="$MC_SIGN_IDENTITY"
        identity_name="$MC_SIGN_IDENTITY"
        return 0
    fi
    local listing line found=() names=()
    listing="$(security find-identity -v -p codesigning 2>/dev/null)" || listing=""
    while IFS= read -r line; do
        [[ "$line" =~ $IDENTITY_LINE_RE ]] || continue
        found+=("${BASH_REMATCH[1]}")
        names+=("${BASH_REMATCH[2]}")
    done < <(printf '%s\n' "$listing" | LC_ALL=C sort -u)
    case "${#found[@]}" in
    0)
        setup_hint
        fail "no valid \"Developer ID Application\" identity in the keychain"
        ;;
    1)
        identity="${found[0]}"
        identity_name="${names[0]}"
        ;;
    *)
        printf 'notarize: found %s Developer ID Application identities:\n' "${#found[@]}" >&2
        printf '  %s\n' "${names[@]}" >&2
        fail "more than one \"Developer ID Application\" identity; set MC_SIGN_IDENTITY to the one to use"
        ;;
    esac
}

check_inputs() {
    [[ "$profile" =~ $PROFILE_RE ]] || fail "MC_NOTARY_PROFILE must be a plain profile name (letters, digits, . _ -)"
    resolve_identity
    if [[ -z "${APPLE_TEAM_ID:-}" && "$identity_name" =~ $TEAM_RE ]]; then
        APPLE_TEAM_ID="${BASH_REMATCH[1]}"
        export APPLE_TEAM_ID
    fi
    log "identity: $identity_name"
    log "notary profile: $profile"
}

# The notary log's summary: status, summary, and each issue's path and message.
print_log_summary() {
    local submission="$1" log_json field issue=0 path message
    log_json="$(xcrun notarytool log "$submission" --keychain-profile "$profile" 2>/dev/null)" \
        || { echo "notarize: could not fetch the notary log for submission $submission" >&2; return 0; }
    for field in status statusSummary; do
        printf 'notarize: log %s: %s\n' "$field" \
            "$(plutil -extract "$field" raw -o - - <<<"$log_json" 2>/dev/null || true)" >&2
    done
    while (( issue < MAX_ISSUES )); do
        message="$(plutil -extract "issues.$issue.message" raw -o - - <<<"$log_json" 2>/dev/null)" || break
        path="$(plutil -extract "issues.$issue.path" raw -o - - <<<"$log_json" 2>/dev/null || true)"
        printf 'notarize: issue: %s: %s\n' "$path" "$message" >&2
        issue=$((issue + 1))
    done
    (( issue > 0 )) || echo "notarize: the log lists no issues" >&2
}

notarise() {
    local app="$1" upload="$work/upload.zip" result="" status submission exit_status=0
    ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$upload"
    log "submitting to the Apple notary service and waiting"
    # A rejected submission may end notarytool with a non-zero status; its JSON still says why.
    result="$(xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait --timeout 60m \
        --output-format json)" || exit_status=$?
    status="$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || true)"
    submission="$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null || true)"
    if [[ -z "$status" ]]; then
        setup_hint
        fail "notarytool submit failed with status $exit_status (is the keychain profile '$profile' set up?)"
    fi
    if [[ "$status" != "Accepted" ]]; then
        if [[ -n "$submission" ]]; then print_log_summary "$submission"; fi
        fail "notarisation status is '$status'"
    fi
    log "notarised (submission $submission)"
}

staple_and_verify() {
    local app="$1" assessment
    xcrun stapler staple "$app" || fail "stapler could not staple the ticket"
    xcrun stapler validate "$app" || fail "the stapled ticket does not validate"
    assessment="$(spctl -a -vvv -t install "$app" 2>&1)" || { printf '%s\n' "$assessment" >&2; fail "Gatekeeper rejects the stapled app"; }
    printf '%s\n' "$assessment"
    grep -q '^source=Notarized Developer ID' <<<"$assessment" || fail "Gatekeeper does not see a notarised Developer ID app"
}

main() {
    if [[ $# -eq 1 && "$1" == "--check" ]]; then
        check_inputs
        return 0
    fi
    [[ $# -eq 2 ]] || fail "usage: notarize-app.sh --check | <path to Octopod.app> <out.zip>"
    local app="$1" out="$2"
    [[ "$app" == /* ]] || app="$CALLER_DIR/$app"
    [[ "$out" == /* ]] || out="$CALLER_DIR/$out"
    [[ "$out" == *.zip ]] || fail "the output must be a .zip"
    check_inputs
    work="$(mktemp -d "${TMPDIR:-/tmp}/mc-notarize.XXXXXX")"
    MC_SIGN_IDENTITY="$identity" "$REPO_DIR/scripts/sign-app.sh" "$app"
    notarise "$app"
    staple_and_verify "$app"
    ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app" "$work/out.zip"
    mv -f "$work/out.zip" "$out"
    log "wrote $out"
}

main "$@"
