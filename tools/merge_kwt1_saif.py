#!/usr/bin/env python3
"""Merge equal-hierarchy Verilator SAIFs by summing time and toggle activity."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import re

STAT = re.compile(r"\((T0|T1|TZ|TX|TB|TC) (\d+)\)")
DURATION = re.compile(r"\(DURATION (\d+)\)")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("inputs", nargs="+", type=Path)
    args = parser.parse_args()
    if len(args.inputs) != 12:
        raise ValueError("exactly twelve per-layer SAIF inputs are required")
    files = [path.open("r", encoding="utf-8") for path in args.inputs]
    layers = []
    durations = []
    args.output.parent.mkdir(parents=True, exist_ok=True)
    try:
        with args.output.open("w", encoding="utf-8") as output:
            for number, lines in enumerate(itertools.zip_longest(*(iter(f) for f in files)), 1):
                first = lines[0]
                if first is None or any(line is None for line in lines[1:]):
                    raise ValueError(f"SAIF line count differs at line {number}")
                duration_match = DURATION.search(first)
                if duration_match:
                    durations_match = [DURATION.search(line) for line in lines]
                    if not all(durations_match):
                        raise ValueError(f"duration structure differs at line {number}")
                    value = sum(int(match.group(1)) for match in durations_match)
                    output.write(DURATION.sub(f"(DURATION {value})", first))
                    continue
                if STAT.search(first):
                    signature = STAT.sub("(<STAT>)", first)
                    if any(STAT.sub("(<STAT>)", line) != signature for line in lines[1:]):
                        raise ValueError(f"SAIF hierarchy differs at line {number}: {first.strip()}")
                    totals = {}
                    for line in lines:
                        for name, value in STAT.findall(line):
                            totals[name] = totals.get(name, 0) + int(value)
                    output.write(STAT.sub(lambda match: f"({match.group(1)} {totals[match.group(1)]})", first))
                    continue
                if any(line != first for line in lines[1:]):
                    raise ValueError(f"SAIF static content differs at line {number}: {first.strip()}")
                output.write(first)
    finally:
        for stream in files:
            stream.close()
    for path in args.inputs:
        text = path.read_text(encoding="utf-8")
        duration = int(DURATION.search(text).group(1))
        summary = json.loads(path.with_name("summary.json").read_text(encoding="utf-8"))
        # Seven reset ticks precede the cycle counter; the final sample is high.
        if (duration + 3334) % 6667:
            raise ValueError(f"{path}: invalid 150MHz clock sampling duration")
        if (duration + 3334) // 6667 - 7 != summary["full_done_cycle"]:
            raise ValueError(f"{path}: SAIF duration does not match full_done_cycle")
        durations.append(duration)
        layers.append({
            "saif": str(path),
            "saif_sha256": digest(path),
            "input_sha256": digest(Path("sim/data/kwt1_12layer") / f"layer{len(layers):02d}.bin"),
            "duration_ps": duration,
            "recorded_clock_cycles": (duration + 3334) // 6667,
            "full_done_cycle": summary["full_done_cycle"],
            "direct_core_cycles": summary["single_encoder_cycles"],
            "direct_with_initial_x_wq_cycles": summary["single_encoder_with_initial_x_wq_cycles"],
            "summary_sha256": digest(path.with_name("summary.json")),
        })
    manifest = {
        "status": "KWT1_12LAYER_SAIF_MERGE_PASS",
        "layer_count": len(layers),
        "method": "sum T0/T1/TZ/TX/TB/TC and DURATION at identical RTL hierarchy paths",
        "clock_period_ps": 6667,
        "clock_mhz": 150.0,
        "duration_ps": sum(durations),
        "recorded_clock_cycles": (sum(durations) + 12 * 3334) // 6667,
        "sum_full_done_cycles": sum(layer["full_done_cycle"] for layer in layers),
        "reset_clock_cycles_excluded_from_full_done": 12 * 7,
        "merged_saif": str(args.output),
        "merged_saif_sha256": digest(args.output),
        "layers": layers,
    }
    args.output.with_name("activity_merge_manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in manifest.items() if key != "layers"}, indent=2))


if __name__ == "__main__":
    main()
