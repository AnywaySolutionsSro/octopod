#!/usr/bin/env bash
# The full merge gate, run on the maintainer's Mac (the Studio) instead of a hosted runner,
# and reported to GitHub as the `studio-gate` commit status that main's ruleset requires.
#
#   scripts/studio-gate.sh <pull request number>
#
# It checks out the pull request's head commit in a fresh detached worktree, runs
# scripts/check.sh (100% coverage), scripts/build-app.sh (ad hoc), scripts/e2e.sh and
# scripts/release.sh pin-sparkle on a copy of the bundle, then sets `studio-gate` on that
# commit: pending while it runs, success or failure at the end. A newer push to the pull
# request needs a new run, because the status belongs to one commit.
#
# Why not GitHub's runners: the hosted macOS VM is too slow for the full suite
# (docs/technical/testing.md, "Slow CI runner"). The hosted `build-and-test` job still runs
# the build and the fast test targets on every push.
#
# Needs: gh, signed in with write access to the repository (commit statuses). The status is
# an attestation by whoever runs this script; only people with write access can set it.
set -euo pipefail
umask 022

readonly CONTEXT="studio-gate"

log() { printf 'studio-gate: %s\n' "$*"; }
fail() { printf 'studio-gate: FAILED, %s\n' "$*" >&2; exit 1; }

[[ $# -eq 1 && "$1" =~ ^[0-9]+$ ]] || fail "usage: studio-gate.sh <pull request number>"
readonly PR="$1"

cd "$(dirname "$0")/.."
readonly REPO_DIR="$PWD"
repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
[[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "unexpected repository name"
sha="$(gh pr view "$PR" --json headRefOid -q .headRefOid)"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || fail "could not read the head commit of pull request $PR"
state="$(gh pr view "$PR" --json state -q .state)"
[[ "$state" == OPEN ]] || fail "pull request $PR is $state"
url="https://github.com/$repo/pull/$PR"

set_status() {
    gh api --silent "repos/$repo/statuses/$sha" -f state="$1" -f context="$CONTEXT" \
        -f description="$2" -f target_url="$url"
}

# The real path: coverage.sh compares paths, and $TMPDIR is under /var, a link to /private/var.
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/mc-studio-gate.XXXXXX")" && pwd -P)"
tree="$work/tree"
result="failure"
finish() {
    local rc=$?
    if [[ "$result" == success ]]; then
        set_status success "check.sh 100%, build-app, e2e and pin-sparkle passed on the Studio"
    else
        set_status failure "the full gate failed on the Studio (exit $rc)" || true
    fi
    git -C "$REPO_DIR" worktree remove --force "$tree" 2>/dev/null || true
    rm -rf "$work"
}

git -C "$REPO_DIR" fetch --quiet origin "pull/$PR/head"
[[ "$(git -C "$REPO_DIR" rev-parse FETCH_HEAD)" == "$sha" ]] || fail "pull request $PR moved while starting; run again"
git -C "$REPO_DIR" worktree add --quiet --detach "$tree" "$sha"
trap finish EXIT
set_status pending "running the full gate on the Studio"
log "pull request $PR at $sha in $tree"

cd "$tree"
log "scripts/check.sh"
scripts/check.sh
log "scripts/build-app.sh (ad hoc)"
MC_SIGN_IDENTITY="-" MC_SKIP_CHECK=1 scripts/build-app.sh
log "scripts/e2e.sh"
scripts/e2e.sh
log "release.sh pin-sparkle on a copy of the bundle"
mkdir -p "$work/pin-check"
ditto build/Octopod.app "$work/pin-check/Octopod.app"
scripts/release.sh pin-sparkle "$work/pin-check/Octopod.app"
result="success"
log "passed; $CONTEXT is success on $sha"
