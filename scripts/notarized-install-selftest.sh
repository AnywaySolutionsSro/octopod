#!/usr/bin/env bash
# Self-test of scripts/install.sh --notarized and scripts/notarize-app.sh, with no Apple
# account and no keychain: a copy of the scripts in a scratch tree, a stand-in build-app.sh
# that makes a tiny bundle, and fake `security`, `codesign`, `xcrun`, `spctl` and `pgrep`
# that record their calls. Nothing reaches the notary service, the real keychain,
# /Applications or the real Desktop: HOME and MC_INSTALL_DIR point into the scratch tree.
# check.sh runs it (macOS only: it uses plutil and ditto).
set -euo pipefail

cd "$(dirname "$0")/.."

readonly HASH_A="0123456789ABCDEF0123456789ABCDEF01234567"
readonly HASH_B="89ABCDEF0123456789ABCDEF0123456789ABCDEF"
readonly NAME_A="Developer ID Application: Test Person (ABCDE12345)"
readonly NAME_B="Developer ID Application: Other Person (FGHIJ67890)"

failures=0
check() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$actual" == "$expected" ]]; then
        printf 'ok    %s\n' "$name"
    else
        printf 'FAIL  %s: expected [%s], got [%s]\n' "$name" "$expected" "$actual" >&2
        failures=$((failures + 1))
    fi
}

tree="$(mktemp -d "${TMPDIR:-/tmp}/mc-notarized-selftest.XXXXXX")"
trap 'rm -rf "$tree"' EXIT
mkdir -p "$tree/scripts" "$tree/Resources" "$tree/bin" "$tree/home/Desktop" "$tree/apps"
cp scripts/install.sh scripts/notarize-app.sh scripts/sign-app.sh "$tree/scripts/"
studio_plist=app.missioncontrol.MissionControl.studio.plist
cp Resources/Octopod.entitlements "Resources/$studio_plist" "$tree/Resources/"

# The stand-in build: records the environment it got, and makes a bundle shaped like the
# real one (two executables, Sparkle with Autoupdate and a relative Current symlink).
cat >"$tree/scripts/build-app.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
printf 'build-app MC_SKIP_CHECK=%s MC_DEV=%s MC_SIGN_IDENTITY=%s\n' \
    "${MC_SKIP_CHECK-unset}" "${MC_DEV-unset}" "${MC_SIGN_IDENTITY-unset}" >>"$FAKE_LOG"
app=build/Octopod.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks/Sparkle.framework/Versions/B"
plutil -create xml1 "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string app.missioncontrol.MissionControl "$app/Contents/Info.plist"
printf 'main' >"$app/Contents/MacOS/Octopod"
printf 'relay' >"$app/Contents/MacOS/mc-relay"
printf 'autoupdate' >"$app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
ln -s B "$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
EOF

cat >"$tree/bin/security" <<'EOF'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >>"$FAKE_LOG"
[[ "$*" == "find-identity -v -p codesigning" ]] || exit 99
printf '%b' "${FAKE_IDENTITIES:-}"
printf '     0 valid identities found\n'
EOF

cat >"$tree/bin/codesign" <<'EOF'
#!/usr/bin/env bash
printf 'codesign %s\n' "$*" >>"$FAKE_LOG"
case " $* " in
*" --display "*)
    printf 'Authority=Developer ID Application: Test Person (ABCDE12345)\n' >&2
    printf 'CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+0 location=embedded\n' >&2
    printf 'Timestamp=1 Jan 2026\nTeamIdentifier=%s\n' "${FAKE_TEAM:-ABCDE12345}" >&2
    ;;
esac
exit 0
EOF

# notarytool answers from FAKE_NOTARY (Accepted, Invalid, or fail); the staple leaves a
# marker in the bundle, so the test sees whether the zip was made after stapling.
cat >"$tree/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
printf 'xcrun %s\n' "$*" >>"$FAKE_LOG"
case "$1 $2" in
"notarytool submit")
    [[ "${FAKE_NOTARY:-Accepted}" != fail ]] || exit 69
    printf '{"id":"11111111-2222-3333-4444-555555555555","status":"%s","message":"done"}\n' "${FAKE_NOTARY:-Accepted}"
    [[ "${FAKE_NOTARY_EXIT:-0}" == 0 ]] || exit "$FAKE_NOTARY_EXIT"
    ;;
"notarytool log")
    printf '{"status":"Invalid","statusSummary":"Archive contains critical validation errors",'
    printf '"issues":[{"path":"upload.zip/Octopod.app/Contents/MacOS/mc-relay","message":"The signature does not include a secure timestamp."}]}\n'
    ;;
"stapler staple") touch "$3/Contents/.fake-stapled" ;;
"stapler validate") [[ -e "$3/Contents/.fake-stapled" ]] ;;
*) exit 99 ;;
esac
EOF

cat >"$tree/bin/spctl" <<'EOF'
#!/usr/bin/env bash
printf 'spctl %s\n' "$*" >>"$FAKE_LOG"
[[ "${FAKE_SPCTL:-accept}" == accept ]] || { printf '%s: rejected\n' "${*: -1}" >&2; exit 3; }
printf '%s: accepted\nsource=Notarized Developer ID\n' "${*: -1}" >&2
EOF

cat >"$tree/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ "${FAKE_RUNNING:-0}" == 1 && "$*" == "-x Octopod" ]]
EOF
chmod +x "$tree/bin"/* "$tree/scripts"/*.sh

git_t() { git -C "$tree" -c user.name=selftest -c user.email=selftest@invalid -c commit.gpgsign=false "$@"; }
git_t init -q -b main
printf 'build/\n' >"$tree/.gitignore"
git_t add -A
git_t commit -q -m selftest
sha="$(git_t rev-parse --short=12 HEAD)"
readonly zip_name="Octopod-$sha-notarized.zip"
readonly desktop="$tree/home/Desktop"
readonly installed="$tree/apps/Octopod.app"
# The bundle's path as the scripts see it (mktemp may return a path with "//").
built="$(cd "$tree" && pwd)/build/Octopod.app"
readonly built

one_identity="  1) $HASH_A \"$NAME_A\"\n  2) $HASH_B \"Apple Development: Test Person (ZZZZZ99999)\"\n"
two_identities="  1) $HASH_A \"$NAME_A\"\n  2) $HASH_B \"$NAME_B\"\n"

# Runs install.sh --notarized in the scratch tree with a clean state; prints OK or ERROR.
# Its output goes to $tree/out, its tool calls to $tree/calls.
run() {
    rm -rf "$tree/apps/Octopod.app" "$tree/build" "$desktop/${zip_name:?}"
    : >"$tree/calls"
    env -u MC_SIGN_IDENTITY -u MC_NOTARY_PROFILE -u APPLE_TEAM_ID -u MC_SKIP_CHECK -u MC_DEV \
        PATH="$tree/bin:$PATH" HOME="$tree/home" MC_INSTALL_DIR="$tree/apps" FAKE_LOG="$tree/calls" \
        "$@" "$tree/scripts/install.sh" --notarized >"$tree/out" 2>&1 && echo OK || echo ERROR
}
calls() { grep -cF -- "$1" "$tree/calls" || true; }
line() { grep -cxF -- "$1" "$tree/calls" || true; }
said() { grep -cF -- "$1" "$tree/out" || true; }
exists() { [[ -e "$1" ]] && echo yes || echo no; }

# Older zips on the Desktop: two this script made, and two it must leave alone.
printf 'old' >"$desktop/Octopod-0123abc-notarized.zip"
printf 'old' >"$desktop/Octopod-0123abcdef01-dirty-notarized.zip"
printf 'keep' >"$desktop/Octopod-1.00.00.zip"
printf 'keep' >"$desktop/Octopod-notes-notarized.zip"

# The happy path: one Developer ID identity, the default profile, the full gate.
check "one identity: succeeds" "OK" "$(run FAKE_IDENTITIES="$one_identity")"
check "the gate runs (no MC_SKIP_CHECK, MC_DEV or MC_SIGN_IDENTITY reach build-app)" "1" \
    "$(calls 'build-app MC_SKIP_CHECK=unset MC_DEV=unset MC_SIGN_IDENTITY=unset')"
check "signs the bundle with the identity's hash, hardened runtime, timestamp, entitlements" "1" \
    "$(line "codesign --force --sign $HASH_A --options runtime --timestamp --identifier app.missioncontrol.MissionControl --entitlements Resources/Octopod.entitlements $built")"
check "signs Sparkle's Autoupdate" "1" \
    "$(calls "--options runtime --timestamp $built/Contents/Frameworks/Sparkle.framework/Versions/Current/Autoupdate")"
check "signs the helper" "1" "$(calls "--identifier app.missioncontrol.MissionControl.mc-relay")"
check "submits with the default profile and waits" "1 1" \
    "$(calls 'xcrun notarytool submit') $(calls '--keychain-profile octopod-notary --wait')"
check "never passes credentials on the command line" "0" \
    "$(grep -cE -- '--(password|key|key-id|issuer|apple-id)( |$)' "$tree/calls" || true)"
check "staples and validates" "1 1" "$(calls 'xcrun stapler staple') $(calls 'xcrun stapler validate')"
check "Gatekeeper assesses the install" "1" "$(calls 'spctl -a -vvv -t install')"
check "takes the team from the identity" "0" "$(said 'not signed by team')"
check "installs the app" "yes" "$(exists "$installed/Contents/.fake-stapled")"
check "includes the Studio agent before signing" "yes" "$(exists "$installed/Contents/Library/LaunchAgents/$studio_plist")"
check "installed agent starts the signed host" "Contents/MacOS/Octopod" \
    "$(plutil -extract BundleProgram raw -o - "$installed/Contents/Library/LaunchAgents/$studio_plist" 2>/dev/null || true)"
check "writes the zip to the Desktop" "yes" "$(exists "$desktop/$zip_name")"
check "the zip holds the stapled app" "1" \
    "$(unzip -l "$desktop/$zip_name" | grep -c 'Octopod.app/Contents/.fake-stapled' || true)"
check "removes its older zips" "no no" \
    "$(exists "$desktop/Octopod-0123abc-notarized.zip") $(exists "$desktop/Octopod-0123abcdef01-dirty-notarized.zip")"
check "keeps other zips" "yes yes" \
    "$(exists "$desktop/Octopod-1.00.00.zip") $(exists "$desktop/Octopod-notes-notarized.zip")"
check "leaves no temporary file on the Desktop" "" "$(find "$desktop" -name '.octopod-zip.*')"
check "says how to install on the laptop" "1" "$(said 'AirDrop it to the laptop')"
check "running app: says to quit it" "OK 1" \
    "$(run FAKE_IDENTITIES="$one_identity" FAKE_RUNNING=1) $(said 'Octopod is running; quit it before opening')"

# MC_SKIP_CHECK=1 reaches build-app.sh; another profile name is used as given.
check "MC_SKIP_CHECK=1: succeeds" "OK" "$(run FAKE_IDENTITIES="$one_identity" MC_SKIP_CHECK=1 MC_NOTARY_PROFILE=other.profile)"
check "MC_SKIP_CHECK=1 reaches build-app" "1" "$(calls 'build-app MC_SKIP_CHECK=1 ')"
check "MC_NOTARY_PROFILE is used" "1" "$(calls '--keychain-profile other.profile --wait')"

# Identity problems fail before the gate runs.
check "no identity: fails" "ERROR" "$(run FAKE_IDENTITIES="")"
check "no identity: says what to set up" "1 1" \
    "$(said 'no valid "Developer ID Application" identity') $(said 'xcrun notarytool store-credentials octopod-notary')"
check "no identity: the gate never runs" "0" "$(calls 'build-app')"
check "two identities: fails" "ERROR" "$(run FAKE_IDENTITIES="$two_identities")"
check "two identities: asks for MC_SIGN_IDENTITY" "1 0" "$(said 'set MC_SIGN_IDENTITY') $(calls 'build-app')"
check "two identities with MC_SIGN_IDENTITY: succeeds" "OK" \
    "$(run FAKE_IDENTITIES="$two_identities" MC_SIGN_IDENTITY="$NAME_A")"
check "MC_SIGN_IDENTITY signs the app and its executable" "2" \
    "$(calls "codesign --force --sign $NAME_A --options runtime --timestamp --identifier app.missioncontrol.MissionControl --entitlements")"
check "MC_SIGN_IDENTITY=- is refused" "ERROR 0" "$(run FAKE_IDENTITIES="$one_identity" MC_SIGN_IDENTITY=-) $(calls 'build-app')"
check "a malformed profile name is refused" "ERROR 0" \
    "$(run FAKE_IDENTITIES="$one_identity" MC_NOTARY_PROFILE='bad profile;x') $(calls 'build-app')"
check "a signature from another team is refused" "ERROR 0" \
    "$(run FAKE_IDENTITIES="$one_identity" FAKE_TEAM=FGHIJ67890) $(calls 'notarytool submit')"

# Notarisation or Gatekeeper failures install nothing and write no zip.
check "rejected: fails" "ERROR" "$(run FAKE_IDENTITIES="$one_identity" FAKE_NOTARY=Invalid)"
check "rejected: prints the log summary" "1 1" \
    "$(said 'Archive contains critical validation errors') $(said 'Contents/MacOS/mc-relay: The signature does not include a secure timestamp.')"
check "rejected: nothing installed, no zip, no staple" "no no 0" \
    "$(exists "$installed") $(exists "$desktop/$zip_name") $(calls 'stapler staple')"
check "rejected with a non-zero exit: prints the log summary" "ERROR 1" \
    "$(run FAKE_IDENTITIES="$one_identity" FAKE_NOTARY=Invalid FAKE_NOTARY_EXIT=1) $(said 'Archive contains critical validation errors')"
check "notarytool fails: says what to set up" "ERROR 1" \
    "$(run FAKE_IDENTITIES="$one_identity" FAKE_NOTARY=fail) $(said "keychain profile 'octopod-notary'")"
check "Gatekeeper rejects: fails, nothing installed" "ERROR no no" \
    "$(run FAKE_IDENTITIES="$one_identity" FAKE_SPCTL=reject) $(exists "$installed") $(exists "$desktop/$zip_name")"

if ((failures > 0)); then
    echo "notarized-install-selftest: $failures FAILED" >&2
    exit 1
fi
echo "notarized-install-selftest: OK"
