#!/usr/bin/env bash
# The Studio loop (PERF2): builds Octopod, makes a separate benchmark copy of it in
# .build/studio-loop/ (its own bundle id and name), runs it on this Mac with the app's own
# fixture data (`--octopod-benchmark transitions --benchmark-fixture`), and prints each
# phase's frames, CPU, idle CPU and memory, and pass or fail against the targets.
#
# Usage: scripts/studio-loop.sh [--scenario transitions|scroll] [--seconds N] [--repeats N]
#                               [--leak-cycles N] [--sample] [--sample-phase PHASE]
#                               [--no-build] [--quick]
#
# --no-build runs the last copy again (or copies the last build when there is none).
#
# --quick rebuilds only the app's binary (`swift build -c release`) and swaps it into the
# last copy: the fastest loop once a full build has made the copy.
#
# It never touches the owner's Octopod: not /Applications/Octopod.app, not its process, not
# its data folder, settings or tmux server. The copy has the bundle id
# app.missioncontrol.MissionControl.benchmark, so macOS keeps its window state and settings
# apart; the fixture run starts no role (no host, no connection, no tmux), uses settings of
# its own (BenchmarkIsolation) and is started as a plain process, so this script knows its
# pid and quits only that pid.
#
# Loop iterations build with MC_SKIP_CHECK=1 (fast); the full gate still runs before a merge.
set -euo pipefail

cd "$(dirname "$0")/.."

readonly OUT=".build/studio-loop"
readonly BENCH_ID="app.missioncontrol.MissionControl.benchmark"
readonly BENCH_NAME="Octopod Bench"
readonly SUITE="app.missioncontrol.octopod-benchmark"
# Targets: frames over budget under 5% (none where feasible), CPU while transitions run
# under 25% of one core, idle CPU after them under 2%, footprint growth over the leak
# check under 8 MB.
readonly MAX_OVER_PERCENT=5
readonly MAX_CPU_PERCENT=25
readonly MAX_IDLE_PERCENT=2
readonly MAX_GROWTH_MB=8

scenario="transitions"
seconds=10
repeats=6
leak=50
sample=0
sample_phase="sessionSwitch"
build=1
quick=0

die() {
    echo "studio-loop: $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --scenario) scenario="${2:-}"; shift 2 ;;
        --seconds) seconds="${2:-}"; shift 2 ;;
        --repeats) repeats="${2:-}"; shift 2 ;;
        --leak-cycles) leak="${2:-}"; shift 2 ;;
        --sample) sample=1; shift ;;
        --sample-phase) sample=1; sample_phase="${2:-}"; shift 2 ;;
        --no-build) build=0; shift ;;
        --quick) quick=1; shift ;;
        *) die "unknown argument '$1'" ;;
    esac
done
[[ "$scenario" =~ ^(transitions|scroll)$ ]] || die "--scenario must be transitions or scroll"
if ! [[ "$seconds" =~ ^[0-9]+$ ]] || (( seconds < 5 || seconds > 300 )); then die "--seconds must be 5 to 300"; fi
if ! [[ "$repeats" =~ ^[0-9]+$ ]] || (( repeats < 1 || repeats > 100 )); then die "--repeats must be 1 to 100"; fi
if ! [[ "$leak" =~ ^[0-9]+$ ]] || (( leak > 500 )); then die "--leak-cycles must be 0 to 500"; fi
[[ "$sample_phase" =~ ^[a-zA-Z]+$ ]] || die "--sample-phase must be a benchmark phase"

mkdir -p "$OUT"
out="$(cd "$OUT" && pwd)"
tag="studio-$(date -u +%Y%m%d-%H%M%S)-$scenario"
app="$out/OctopodBench.app"

# Signs the copy ad hoc again, as the benchmark's own bundle id.
sign_copy() {
    codesign --force --sign - --identifier "$BENCH_ID" --entitlements Resources/Octopod.entitlements "$app/Contents/MacOS/Octopod"
    codesign --force --sign - --identifier "$BENCH_ID" --entitlements Resources/Octopod.entitlements "$app"
}

if (( quick )); then
    [[ -d "$app" ]] || die "--quick needs an earlier full run's copy"
    swift build -c release --product Octopod >"$out/build-$tag.log" 2>&1 || {
        tail -20 "$out/build-$tag.log" >&2
        die "build failed"
    }
    binary="$app/Contents/MacOS/Octopod"
    install -m 0755 "$(swift build -c release --show-bin-path)/Octopod" "$binary"
    while read -r rpath; do
        install_name_tool -delete_rpath "$rpath" "$binary"
    done < <(otool -l "$binary" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }')
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$binary"
    build=0
fi
if (( build )); then
    MC_SKIP_CHECK=1 scripts/build-app.sh >"$out/build-$tag.log" 2>&1 || {
        tail -20 "$out/build-$tag.log" >&2
        die "build failed"
    }
fi

# --no-build runs the last copy again when there is one.
if (( build )) || [[ ! -d "$app" ]]; then
    [[ -d build/Octopod.app ]] || die "no build/Octopod.app"
    # The benchmark copy: its own bundle id and name.
    rm -rf "$app"
    ditto build/Octopod.app "$app"
fi
plutil -replace CFBundleIdentifier -string "$BENCH_ID" "$app/Contents/Info.plist"
plutil -replace CFBundleName -string "$BENCH_NAME" "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "$BENCH_NAME" "$app/Contents/Info.plist"
sign_copy 2>/dev/null
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "$BENCH_ID" ]] || die "the copy kept the app's bundle id"

pid=""
cleanup() {
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
        kill -KILL "$pid" 2>/dev/null || true
    fi
    # The copy's own settings and window state; never the app's.
    defaults delete "$SUITE" >/dev/null 2>&1 || true
    defaults delete "$BENCH_ID" >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/Saved Application State/$BENCH_ID.savedState"
}
trap cleanup EXIT

args=(--octopod-benchmark "$scenario" --benchmark-fixture --benchmark-seconds "$seconds"
      --benchmark-repeats "$repeats" --benchmark-leak-cycles "$leak" --benchmark-out "$out" --benchmark-tag "$tag")
"$app/Contents/MacOS/Octopod" "${args[@]}" -ApplePersistenceIgnoreState YES >"$out/app-$tag.log" 2>&1 &
pid=$!
echo "studio-loop: benchmark $tag started (pid $pid)"

deadline=$(( $(date +%s) + 120 + seconds + repeats * 40 + leak * 2 ))
sampled=0
while :; do
    status="$(cat "$out/status-$tag.txt" 2>/dev/null || true)"
    [[ "$status" == "done" ]] && break
    kill -0 "$pid" 2>/dev/null || die "the benchmark copy exited early (last phase: ${status:-none}); see $out/app-$tag.log"
    if (( sample && !sampled )) && [[ "$status" == "$sample_phase" ]]; then
        sampled=1
        sample "$pid" 4 -file "$out/sample-$tag.txt" >/dev/null 2>&1 || true
    fi
    (( $(date +%s) < deadline )) || die "no result within the time limit (last phase: ${status:-none})"
    sleep 1
done
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
echo "studio-loop: result in $out/result-$tag.json"
(( sampled )) && echo "studio-loop: sample in $out/sample-$tag.txt"

python3 -I scripts/studio-loop-report.py "$out/result-$tag.json" \
    "$MAX_OVER_PERCENT" "$MAX_CPU_PERCENT" "$MAX_IDLE_PERCENT" "$MAX_GROWTH_MB"
