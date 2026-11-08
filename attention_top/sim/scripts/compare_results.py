#!/usr/bin/env python3
"""Compare two attention regression reports, excluding descriptive metadata."""

import json
import sys
from pathlib import Path


def load(path):
    with Path(path).open("r", encoding="utf-8") as stream:
        report = json.load(stream)
    report.pop("model", None)
    report.pop("input", None)
    return report


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: compare_results.py BASELINE.json CANDIDATE.json")
    baseline = load(sys.argv[1])
    candidate = load(sys.argv[2])
    if baseline != candidate:
        raise SystemExit("regression reports differ beyond model/input metadata")
    print("NUMERICAL_AND_CYCLE_RESULTS_IDENTICAL")


if __name__ == "__main__":
    main()
