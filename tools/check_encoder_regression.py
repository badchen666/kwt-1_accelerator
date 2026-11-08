#!/usr/bin/env python3
"""Compare a complete Encoder run with the frozen accepted baseline."""
import argparse
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--result-dir", default="results/encoder_full")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    result = Path(args.result_dir)
    if not result.is_absolute():
        result = (Path.cwd() / result).resolve()
    baseline = root / "sim" / "baseline"

    actual_summary = json.loads((result / "summary.json").read_text(encoding="utf-8"))
    expected_summary = json.loads((baseline / "summary.json").read_text(encoding="utf-8"))
    numeric = json.loads((result / "independent_numeric_check.json").read_text(encoding="utf-8"))

    failures = []
    if numeric.get("status") != "PASS":
        failures.append("independent integer Golden check did not pass")
    if actual_summary != expected_summary:
        for key in sorted(set(actual_summary) | set(expected_summary)):
            if actual_summary.get(key) != expected_summary.get(key):
                failures.append(
                    f"summary.{key}: expected {expected_summary.get(key)!r}, "
                    f"got {actual_summary.get(key)!r}"
                )
    if failures:
        for failure in failures:
            print(f"ENCODER_REGRESSION_ERROR: {failure}")
        raise SystemExit(1)

    print(
        "ENCODER_REGRESSION_PASS: "
        f"{actual_summary['single_encoder_cycles']} cycles, "
        f"{actual_summary['single_encoder_microseconds_150mhz']:.6f} us @ 150 MHz; "
        "independent integer Golden and frozen timing/traffic baseline match"
    )


if __name__ == "__main__":
    main()
