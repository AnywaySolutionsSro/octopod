#!/usr/bin/env bash
# Builds Octopod.app (the full merge gate runs first) and installs it. A copy from before
# the rename (AI Mission Control.app, same bundle identifier) is replaced on this Mac.
#
#   scripts/install.sh --local            this Mac: /Applications, or ~/Applications when
#                                          /Applications is not writable
#   scripts/install.sh --to <laptop-host> another Mac over ssh: ~/Applications there (no sudo)
#   scripts/install.sh --notarized        this Mac, like --local, but signed with the Developer ID
#                                          identity, notarised and stapled (scripts/notarize-app.sh),
#                                          and zipped to ~/Desktop/Octopod-<commit>-notarized.zip
#                                          for AirDrop to the laptop. MC_SKIP_CHECK=1 skips the gate
#                                          for a quick rebuild; nothing else does.
#
# The flags may be given together. The host is checked like HostAddress: `host` or
# `user@host`, each part starting with a letter or digit, then letters, digits, `.`, `_`, `-`.
set -euo pipefail

cd "$(dirname "$0")/.."

readonly APP_NAME="Octopod.app"
readonly LEGACY_APP_NAME="AI Mission Control.app"
readonly APP="build/$APP_NAME"
readonly HOST_PART='[A-Za-z0-9][A-Za-z0-9._-]*'
readonly HOST_REGEX="^${HOST_PART}(@${HOST_PART})?$"
readonly MAX_HOST_LENGTH=255
# Only the selftest (scripts/notarized-install-selftest.sh) sets it, to a temporary folder.
readonly INSTALL_DIR="${MC_INSTALL_DIR:-/Applications}"
readonly ZIP_PREFIX="Octopod-"
readonly ZIP_SUFFIX="-notarized.zip"
# Octopod-<short commit>[-dirty]-notarized.zip: the only zips this script makes or removes.
readonly ZIP_NAME_RE='^Octopod-[0-9a-f]{7,40}(-dirty)?-notarized\.zip$'

usage() {
    echo "usage: scripts/install.sh [--local | --notarized] [--to <user@laptop-host>]" >&2
    exit 2
}

valid_host() {
    local host=$1
    # Bracket ranges are plain ASCII only in the C locale.
    local LC_ALL=C
    (( ${#host} <= MAX_HOST_LENGTH )) && [[ "$host" =~ $HOST_REGEX ]]
}

install_local() {
    local dest="$INSTALL_DIR"
    if [[ ! -w "$dest" ]]; then
        dest="$HOME/Applications"
        mkdir -p "$dest"
    fi
    if pgrep -x Octopod >/dev/null 2>&1 || pgrep -x MissionControl >/dev/null 2>&1; then
        echo "install: Octopod is running; quit it before opening the new copy." >&2
    fi
    # Copy next to the target, then swap, so a failed copy never leaves a broken app.
    # `staging` is global so the EXIT trap removes it on any failure.
    staging="$(mktemp -d "$dest/.octopod-install.XXXXXX")"
    ditto "$APP" "$staging/$APP_NAME"
    codesign --verify --strict --deep "$staging/$APP_NAME"
    rm -rf -- "${dest:?}/$APP_NAME"
    mv "$staging/$APP_NAME" "$dest/$APP_NAME"
    rmdir "$staging"
    staging=""
    if [[ -d "$dest/$LEGACY_APP_NAME" ]]; then
        rm -rf -- "${dest:?}/$LEGACY_APP_NAME"
        echo "install: removed the copy from before the rename, $dest/$LEGACY_APP_NAME"
    fi
    installed_local="$dest/$APP_NAME"
    echo "install: installed $installed_local"
}

install_remote() {
    local host=$1
    # The destination is relative to the remote home: ~/Applications/Octopod.app.
    rsync -a --delete -e ssh "$APP" "$host:Applications/"
    echo "install: installed $host:~/Applications/$APP_NAME"
    echo "install: if $host still has ~/Applications/$LEGACY_APP_NAME (before the rename), delete it there"
}

next_steps() {
    cat <<EOF

Next steps (details in README.md):
EOF
    if [[ -n "$installed_local" ]]; then
        cat <<EOF
  This Mac (the Studio):
    1. open "$installed_local" and choose "This Mac runs the sessions" (role both).
    2. Allow notifications when asked.
    3. System Settings > General > Sharing > Remote Login: on, so the laptop can reach it.
    4. Optional ntfy push: set "enabled": true in
       ~/Library/Application Support/Octopod/config.json, restart the app,
       and subscribe to its "topic" in the ntfy app on your phone.
EOF
    fi
    if [[ -n "$desktop_zip" ]]; then
        cat <<EOF
  The laptop, from the notarised zip:
    1. AirDrop $desktop_zip to the laptop.
    2. Quit Octopod there, double-click the zip in Downloads, and move Octopod to
       /Applications, replacing the older copy.
    3. Open it. It is notarised, so macOS opens it after the usual confirmation.
EOF
    fi
    if [[ -n "$remote_host" ]]; then
        cat <<EOF
  The laptop ($remote_host):
    1. Open ~/Applications/Octopod.app and choose "Connect to my Studio" (role client).
    2. Enter the Studio as user@studio (your ssh destination) and its control socket,
       /Users/<studio-user>/Library/Application Support/Octopod/control.sock.
    3. Check first that 'ssh user@studio true' works without a password prompt (keys only).
EOF
    fi
}

# The commit the build comes from, with -dirty when the worktree has changes.
commit_label() {
    local sha
    sha="$(git rev-parse --short=12 HEAD)"
    if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then sha="$sha-dirty"; fi
    printf '%s' "$sha"
}

# The gate (unless MC_SKIP_CHECK=1), an ad hoc local build exactly as --local makes it, then
# the Developer ID signature, notarisation and stapling. The identity and the profile name
# are checked first, so a missing certificate fails before the long gate.
build_notarized() {
    local build_env=(env -u MC_SKIP_CHECK -u MC_DEV -u MC_SIGN_IDENTITY)
    scripts/notarize-app.sh --check
    # Named after the tree the gate checks, before anything is built.
    notarized_zip="build/$ZIP_PREFIX$(commit_label)$ZIP_SUFFIX"
    if [[ "${MC_SKIP_CHECK:-}" == "1" ]]; then build_env+=(MC_SKIP_CHECK=1); fi
    "${build_env[@]}" scripts/build-app.sh
    scripts/notarize-app.sh "$APP" "$notarized_zip"
}

# Puts the zip on the Desktop (copied next to it, then renamed), then removes the older zips
# this script made there. Nothing else on the Desktop is touched.
zip_to_desktop() {
    local desktop="$HOME/Desktop" name old
    name="$(basename "$notarized_zip")"
    mkdir -p "$desktop"
    desktop_tmp="$(mktemp "$desktop/.octopod-zip.XXXXXX")"
    cp "$notarized_zip" "$desktop_tmp"
    mv -f "$desktop_tmp" "$desktop/$name"
    desktop_tmp=""
    for old in "$desktop/$ZIP_PREFIX"*"$ZIP_SUFFIX"; do
        [[ -f "$old" && ! -L "$old" ]] || continue
        [[ "$(basename "$old")" != "$name" ]] || continue
        if [[ "$(basename "$old")" =~ $ZIP_NAME_RE ]]; then
            rm -f -- "$old"
            echo "install: removed the older $old"
        fi
    done
    desktop_zip="$desktop/$name"
    echo "install: wrote $desktop_zip (AirDrop it to the laptop)"
}

remove_staging() {
    local status=$?
    if [[ -n "$staging" && "$(basename "$staging")" == .octopod-install.* && -d "$staging" ]]; then
        rm -rf -- "$staging"
    fi
    if [[ -n "$desktop_tmp" && "$(basename "$desktop_tmp")" == .octopod-zip.* && -f "$desktop_tmp" ]]; then
        rm -f -- "$desktop_tmp"
    fi
    exit "$status"
}

local_flag=0
notarized=0
remote_host=""
installed_local=""
staging=""
notarized_zip=""
desktop_tmp=""
desktop_zip=""
trap remove_staging EXIT
trap 'exit 130' INT TERM
while (($#)); do
    case "$1" in
        --local) local_flag=1; shift ;;
        --notarized) notarized=1; local_flag=1; shift ;;
        --to)
            (($# >= 2)) || usage
            valid_host "$2" || { echo "install: invalid host '$2' (use host or user@host)" >&2; exit 2; }
            remote_host=$2
            shift 2
            ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done
(( local_flag == 1 )) || [[ -n "$remote_host" ]] || usage

if (( notarized == 1 )); then
    build_notarized
else
    # Always the full gate: never a build that skipped check.sh.
    env -u MC_SKIP_CHECK -u MC_DEV scripts/build-app.sh
fi

if (( local_flag == 1 )); then
    install_local
fi
if (( notarized == 1 )); then
    zip_to_desktop
fi
if [[ -n "$remote_host" ]]; then
    install_remote "$remote_host"
fi
next_steps
