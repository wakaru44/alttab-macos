#!/usr/bin/env python3
"""Print line coverage of one target from an .xcresult and fail below a threshold.

Usage: coverage_check.py RESULT.xcresult [--target AltTab.app] [--min 60]
Stdlib only. Needs `xcrun xccov` (Xcode). Exit 0 = pass, 1 = below min, 2 = error.
"""
import argparse
import json
import subprocess
import sys


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("xcresult")
    ap.add_argument("--target", default="AltTab.app")
    ap.add_argument("--min", type=float, default=60.0)
    ap.add_argument("--report-only", action="store_true", help="print the number, never fail on threshold")
    args = ap.parse_args()

    try:
        out = subprocess.run(
            ["xcrun", "xccov", "view", "--report", "--json", args.xcresult],
            check=True, capture_output=True, text=True,
        ).stdout
        report = json.loads(out)
    except (subprocess.CalledProcessError, json.JSONDecodeError, FileNotFoundError) as exc:
        print(f"coverage: cannot read coverage from {args.xcresult}: {exc}", file=sys.stderr)
        return 2

    targets = {t["name"]: t for t in report.get("targets", [])}
    target = targets.get(args.target)
    if target is None:
        print(f"coverage: target {args.target!r} not in report; have {sorted(targets)}", file=sys.stderr)
        return 2

    pct = target["lineCoverage"] * 100
    print(f"coverage: {args.target} line coverage = {pct:.2f}% "
          f"({target['coveredLines']}/{target['executableLines']} lines), minimum {args.min:.0f}%")
    if args.report_only or pct >= args.min:
        return 0
    print(f"coverage: FAIL, {pct:.2f}% < {args.min:.0f}%", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
