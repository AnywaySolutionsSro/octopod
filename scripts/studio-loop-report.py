"""Prints a Studio loop result (scripts/studio-loop.sh) and checks it against the targets.

Usage: studio-loop-report.py RESULT.json MAX_OVER_PERCENT MAX_CPU_PERCENT MAX_IDLE_PERCENT MAX_GROWTH_MB
       studio-loop-report.py --self-test

Exit status: 0 when every check passes, 1 when one fails, 2 when the run stopped early.
"""

import json
import sys

# Phases whose numbers are checked: every transition, and the scroll.
CHECKED = ["scroll", "sidebar", "sessionList", "inspector", "supervisor", "sessionSwitch", "projectTabs", "liveResize",
           "resize"]


def phase_line(p):
    f = p["frames"]
    idle = p.get("idleAfter")
    mem = p.get("memory") or {}
    per = p.get("cpuMsPerTransition")
    return (f"  {p['phase']:<13} p50 {f['p50Ms']:6.2f}  p95 {f['p95Ms']:6.2f}  max {f['longestMs']:7.1f}  "
            f"over {f['overBudget']:3d} ({f['overBudgetPercent']:5.1f}%)  cpu {p['cpuPercent']:5.1f}%"
            + (f" ({per:5.1f} ms/transition)" if per is not None else "")
            + (f"  idle {idle['cpuPercent']:4.1f}%" if idle else "")
            + (f"  rss {mem.get('residentMB', 0):6.1f}  peak {mem.get('peakResidentMB', 0):6.1f}  "
               f"footprint {mem.get('footprintMB', 0):6.1f} MB" if mem else ""))


def checks(r, max_over, max_cpu, max_idle, max_growth):
    """The (text, passed) checks of a result."""
    out = []
    for p in r["phases"]:
        if p["phase"] not in CHECKED:
            continue
        f = p["frames"]
        out.append((f"{p['phase']}: over budget {f['overBudgetPercent']:.1f}% < {max_over:g}%",
                    f["overBudgetPercent"] < max_over))
        out.append((f"{p['phase']}: CPU {p['cpuPercent']:.1f}% < {max_cpu:g}%", p["cpuPercent"] < max_cpu))
        idle = p.get("idleAfter")
        if idle:
            out.append((f"{p['phase']}: idle after {idle['cpuPercent']:.1f}% < {max_idle:g}%",
                        idle["cpuPercent"] < max_idle))
    for leak in r.get("leaks", []):
        out.append((f"{leak['phase']}: footprint grew {leak['growthMB']:.1f} MB over {leak['cycles']} < {max_growth:g} MB",
                    leak["growthMB"] < max_growth))
    return out


def report(r, max_over, max_cpu, max_idle, max_growth, write=print):
    if r.get("error"):
        write(f"FAIL: the run stopped: {r['error']}")
        return 2
    env = r["environment"]
    write(f"screen: {env['screenName']} {env['refreshHz']} Hz @{env['scale']:g}x, budget {env['budgetMs']:.2f} ms, "
          f"window {env['windowWidth']:.0f}x{env['windowHeight']:.0f}, fixture: {r.get('fixture', False)}")
    for p in r["phases"]:
        write(phase_line(p))
    for leak in r.get("leaks", []):
        write(f"  leak {leak['phase']:<11} {leak['cycles']:4d} cycles  footprint {leak['before']['footprintMB']:.1f} -> "
              f"{leak['after']['footprintMB']:.1f} MB ({leak['growthMB']:+.1f})  rss {leak['before']['residentMB']:.1f} -> "
              f"{leak['after']['residentMB']:.1f} MB")
    results = checks(r, max_over, max_cpu, max_idle, max_growth)
    for text, passed in results:
        write(("  pass " if passed else "  FAIL ") + text)
    ok = all(passed for _, passed in results)
    write("PASS" if ok else "FAIL")
    return 0 if ok else 1


def self_test():
    frames = {"p50Ms": 8.3, "p95Ms": 8.4, "longestMs": 20.0, "overBudget": 1, "overBudgetPercent": 0.5}
    mem = {"residentMB": 200.0, "peakResidentMB": 220.0, "footprintMB": 150.0}
    good = {
        "environment": {"screenName": "Studio Display", "refreshHz": 60, "scale": 2, "budgetMs": 16.67,
                        "windowWidth": 1200, "windowHeight": 800},
        "fixture": True,
        "phases": [
            {"phase": "idle", "frames": frames, "cpuPercent": 1.0},
            {"phase": "sidebar", "frames": frames, "cpuPercent": 10.0, "cpuMsPerTransition": 80.0,
             "idleAfter": {"cpuPercent": 0.5}, "memory": mem},
        ],
        "leaks": [{"phase": "leakSwitch", "cycles": 50, "before": mem, "after": mem, "growthMB": 0.0}],
    }
    lines = []
    assert report(good, 5, 25, 2, 8, lines.append) == 0, lines
    assert lines[-1] == "PASS" and any("idle  0.5%" in line for line in lines), lines
    assert len(checks(good, 5, 25, 2, 8)) == 4, "the idle phase is not checked"
    busy = json.loads(json.dumps(good))
    busy["phases"][1]["idleAfter"]["cpuPercent"] = 7.0
    assert report(busy, 5, 25, 2, 8, lines.append) == 1
    leaky = json.loads(json.dumps(good))
    leaky["leaks"][0]["growthMB"] = 30.0
    assert report(leaky, 5, 25, 2, 8, lines.append) == 1
    assert report({"error": "no window"}, 5, 25, 2, 8, lines.append) == 2
    print("studio-loop-report: self-test OK")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        sys.exit(0)
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    with open(sys.argv[1]) as handle:
        result = json.load(handle)
    sys.exit(report(result, *map(float, sys.argv[2:])))
