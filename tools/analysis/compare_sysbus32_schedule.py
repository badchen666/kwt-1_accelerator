#!/usr/bin/env python3
"""Compare baseline and pipelined SysBus contest captures and check acceptance."""
from pathlib import Path
import argparse
import json


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("baseline", type=Path)
    parser.add_argument("pipeline", type=Path)
    parser.add_argument("--target", type=float, default=35.0)
    args = parser.parse_args()
    base = json.loads(args.baseline.read_text())
    pipe = json.loads(args.pipeline.read_text())
    for name, result in (("baseline", base), ("pipeline", pipe)):
        if result["status"] != "SYSBUS32_CONTEST_PASS" or result["valid_windows"] != 12:
            raise RuntimeError(f"{name}: incomplete contest capture")
        for record in result["records"]:
            if record["status"] != "E203_RTL_ENCODER_2X2_PASS":
                raise RuntimeError(f"{name}: layer {record['layer']} failed")
            for key, value in record.items():
                if key.endswith("mismatches") and value != 0:
                    raise RuntimeError(f"{name}: layer {record['layer']} {key}={value}")
    layers = base["layers_per_task"]
    old_layer = base["average_task_cycles"] / layers
    new_layer = pipe["average_task_cycles"] / layers
    old_rate = base["throughput_task_s"]
    new_rate = pipe["throughput_task_s"]
    target_layer = 150e6 / (args.target * layers)
    first = pipe["records"][0]
    summary = {
        "baseline_task_cycles": base["average_task_cycles"],
        "pipeline_task_cycles": pipe["average_task_cycles"],
        "baseline_layer_cycles": old_layer,
        "pipeline_layer_cycles": new_layer,
        "saved_cycles_per_layer": old_layer - new_layer,
        "latency_reduction_percent": (1 - new_layer / old_layer) * 100,
        "baseline_throughput_task_s": old_rate,
        "pipeline_throughput_task_s": new_rate,
        "throughput_increase_percent": (new_rate / old_rate - 1) * 100,
        "target_throughput_task_s": args.target,
        "target_margin_percent": (new_rate / args.target - 1) * 100,
        "target_cycle_margin_per_layer": target_layer - new_layer,
        "doorbell_cycle": first["doorbell_cycle"],
        "copy_done_cycle": first["copy_done_cycle"],
        "done_cycle": first["done_cycle"],
        "copy_compute_window_overlap_cycles": first["copy_compute_window_overlap_cycles"],
        "doorbell_to_done_cycles": first["doorbell_to_done_cycles"],
        "all_12_layers_bit_exact": True,
    }
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
