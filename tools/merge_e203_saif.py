#!/usr/bin/env python3
"""Merge twelve full-E203-window SAIFs at identical engine hierarchy paths."""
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
                    matches = [DURATION.search(line) for line in lines]
                    if not all(matches):
                        raise ValueError(f"duration structure differs at line {number}")
                    output.write(DURATION.sub(f"(DURATION {sum(int(m.group(1)) for m in matches)})", first))
                    continue
                if STAT.search(first):
                    signature = STAT.sub("(<STAT>)", first)
                    if any(STAT.sub("(<STAT>)", line) != signature for line in lines[1:]):
                        raise ValueError(f"SAIF hierarchy differs at line {number}: {first.strip()}")
                    totals = {}
                    for line in lines:
                        for name, value in STAT.findall(line):
                            totals[name] = totals.get(name, 0) + int(value)
                    output.write(STAT.sub(lambda m: f"({m.group(1)} {totals[m.group(1)]})", first))
                    continue
                if any(line != first for line in lines[1:]):
                    raise ValueError(f"SAIF static content differs at line {number}: {first.strip()}")
                output.write(first)
    finally:
        for stream in files:
            stream.close()
    for index, path in enumerate(args.inputs):
        text = path.read_text(encoding="utf-8")
        duration = int(DURATION.search(text).group(1))
        summary = json.loads(path.with_name("summary.json").read_text(encoding="utf-8"))
        if (duration + 3334) % 6667:
            raise ValueError(f"{path}: invalid 150MHz clock sampling duration")
        complete_cycle = (duration + 3334) // 6667
        if complete_cycle != summary["complete_cycle"]:
            raise ValueError(f"{path}: SAIF duration does not match E203 complete_cycle")
        if summary["status"] != "E203_RTL_ENCODER_2X2_PASS":
            raise ValueError(f"{path}: E203 functional regression did not pass")
        durations.append(duration)
        layers.append({
            "layer": index,
            "saif": str(path),
            "saif_sha256": digest(path),
            "input_sha256": digest(Path("sim/data/kwt1_12layer") / f"layer{index:02d}.bin"),
            "duration_ps": duration,
            "recorded_clock_cycles": complete_cycle,
            "boot_to_complete_cycles": summary["boot_to_complete_cycles"],
            "boot_to_doorbell_cycles": summary["boot_to_doorbell_cycles"],
            "doorbell_to_done_cycles": summary["doorbell_to_done_cycles"],
            "summary_sha256": digest(path.with_name("summary.json")),
        })
    manifest = {
        "status": "KWT1_12LAYER_E203_SAIF_MERGE_PASS",
        "layer_count": len(layers),
        "method": "sum T0/T1/TZ/TX/TB/TC and DURATION at identical u_engine hierarchy paths",
        "clock_period_ps": 6667,
        "clock_mhz": 150.0,
        "duration_ps": sum(durations),
        "recorded_clock_cycles": (sum(durations) + 12 * 3334) // 6667,
        "sum_boot_to_complete_cycles": sum(layer["boot_to_complete_cycles"] for layer in layers),
        "pre_boot_clock_cycles_in_saif": sum(layer["recorded_clock_cycles"] - layer["boot_to_complete_cycles"] for layer in layers),
        "merged_saif": str(args.output),
        "merged_saif_sha256": digest(args.output),
        "layers": layers,
    }
    args.output.with_name("activity_merge_manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in manifest.items() if key != "layers"}, indent=2))


if __name__ == "__main__":
    main()
