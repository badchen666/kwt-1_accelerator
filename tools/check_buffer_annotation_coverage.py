#!/usr/bin/env python3
"""Verify that every AB/WB traffic event belongs to a labelled activity window."""
import importlib.util
import json
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PLOT = ROOT / "tools" / "plot_full_encoder_swimlane.py"
RESULT = Path(os.environ.get("FULL_RESULT_DIR", str(ROOT / "results" / "encoder_full")))
spec = importlib.util.spec_from_file_location("encoder_swimlane", PLOT)
plot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plot)


def runs(cycles, core_start):
    if not cycles:
        return []
    result = []
    start = previous = cycles[0]
    for cycle in cycles[1:]:
        if cycle != previous + 1:
            result.append([start - core_start, previous + 1 - core_start])
            start = cycle
        previous = cycle
    result.append([start - core_start, previous + 1 - core_start])
    return result


def check_banks(traffic, annotations, origin):
    banks = {}
    total_uncovered = 0
    for prefix, bank, base in plot.BUFFER_BANKS:
        bank_result = {}
        for operation in ("read", "write"):
            actual = [row["cycle"] for row in traffic if row[f"{prefix}_{operation}_bank"] == bank]
            items = [item for item in annotations[base] if item["operation"] == operation]
            uncovered = [cycle for cycle in actual if not any(
                item["start"] <= cycle - origin < item["end"] for item in items)]
            total_uncovered += len(uncovered)
            bank_result[operation] = {
                "actual_events": len(actual), "labelled_windows": len(items),
                "uncovered_events": len(uncovered),
                "uncovered_cycle_runs": runs(uncovered, origin),
            }
        banks[base.upper()] = bank_result
    return banks, total_uncovered


def main():
    data = json.loads((RESULT / "timeline.json").read_text(encoding="utf-8"))
    core_start, core_end = data["core_start"], data["core_end"]
    display_start = next(event["start"] for event in data["intervals"]
                         if event["name"] == "initial_X_to_AB0")
    traffic = plot.load_traffic(core_start, core_end)
    annotations = plot.collect_buffer_annotations(traffic, data, core_start)
    banks, core_uncovered = check_banks(traffic, annotations, core_start)
    display_traffic = plot.load_traffic(display_start, core_end)
    display_annotations = plot.collect_buffer_annotations(display_traffic, data, display_start)
    display_banks, display_uncovered = check_banks(display_traffic, display_annotations, display_start)
    status = "PASS" if core_uncovered == 0 and display_uncovered == 0 else "FAIL_UNLABELLED_BUFFER_TRAFFIC"
    report = {"status": status, "banks": banks, "display_start_cycle": display_start,
              "display_cycles": core_end - display_start, "display_banks": display_banks,
              "display_uncovered_events": display_uncovered, "wb_annotations_20_to_40_us": []}
    initial_cycles = core_start - display_start
    report["initial_load_annotations"] = [
        {"bank": base.upper(), "operation": item["operation"], "data": item["text"],
         "display_start": item["start"], "display_end": item["end"]}
        for base in ("ab0", "ab1", "wb0", "wb1") for item in display_annotations[base]
        if item["start"] < initial_cycles]
    for base in ("wb0", "wb1"):
        for item in annotations[base]:
            if item["end"] >= 3000 and item["start"] <= 6000:
                report["wb_annotations_20_to_40_us"].append({
                    "bank": base.upper(), "operation": item["operation"], "data": item["text"],
                    "core_start": item["start"], "core_end": item["end"],
                })
    output = RESULT / "buffer_annotation_coverage.json"
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"BUFFER_ANNOTATION_COVERAGE_{report['status']} path={output}")
    return 0 if report["status"] == "PASS" else 2


if __name__ == "__main__":
    raise SystemExit(main())
