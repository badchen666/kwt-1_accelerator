#!/usr/bin/env python3
"""Verify that every accepted shared-SRAM read has a swimlane annotation."""
import importlib.util
import json
import os
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PLOT = ROOT / "tools" / "plot_full_encoder_swimlane.py"
RESULT = Path(os.environ.get("FULL_RESULT_DIR", str(ROOT / "results" / "encoder_full")))
OUTPUT = RESULT / "sram_read_annotation_coverage.json"

spec = importlib.util.spec_from_file_location("encoder_swimlane", PLOT)
plot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plot)


def coverage_stats(rows, items, required):
    actual = [row["cycle"] for row in rows if row["sram_read_bytes"]]
    coverage = Counter(cycle for item in items for cycle in item["cycles"])
    uncovered = [cycle for cycle in actual if coverage[cycle] == 0]
    duplicated = [cycle for cycle in actual if coverage[cycle] != 1]
    keys = {item["key"] for item in items}
    return {
        "accepted_read_events": len(actual),
        "accepted_read_bytes": sum(row["sram_read_bytes"] for row in rows),
        "data_read_events": sum(item["events"] for item in items if not item["control"]),
        "uncovered_events": len(uncovered),
        "uncovered_cycles": uncovered,
        "duplicated_or_invalid_coverage_events": len(duplicated),
        "missing_required_annotations": sorted(required - keys),
        "byte_coverage_mismatch": sum(row["sram_read_bytes"] for row in rows) != sum(
            item["read_bytes"] for item in items),
    }


def valid(stats, track_count):
    return (not stats["uncovered_events"] and not stats["duplicated_or_invalid_coverage_events"]
            and not stats["missing_required_annotations"] and not stats["byte_coverage_mismatch"]
            and track_count <= 3)


def main():
    data = json.loads(plot.TIMELINE.read_text(encoding="utf-8"))
    core_start, core_end = data["core_start"], data["core_end"]
    display_start = next(event["start"] for event in data["intervals"]
                         if event["name"] == "initial_X_to_AB0")
    required = {"Wk", "Wv", "Wc", "W1", "W2", "Q", "K", "V", "PV_lo", "PV_hi",
                "b1", "LN1", "LN2", "control"}
    if not any(event["kind"] == "gelu_rtl" for event in data["intervals"]):
        required |= {"quant:G_c0", "quant:G_c1", "quant:G_hi"}
    else:
        required.add("FFN1_Q88_spill")
    if any(event["name"] == "G_hi_SRAM_to_AB0" for event in data["intervals"]):
        required.add("G_hi")
    rows = plot.load_traffic(core_start, core_end)
    items, track_count = plot.collect_sram_read_annotations(rows, data, core_start)
    core_stats = coverage_stats(rows, items, required)
    display_rows = plot.load_traffic(display_start, core_end)
    display_items, display_track_count = plot.collect_sram_read_annotations(display_rows, data, display_start)
    display_stats = coverage_stats(display_rows, display_items, required | {"X_offline", "Wq"})
    passed = valid(core_stats, track_count) and valid(display_stats, display_track_count)
    report = {
        "status": "PASS" if passed else "FAIL",
        "core_start_cycle": core_start,
        "core_end_cycle": core_end,
        **core_stats,
        "control_descriptor_reads": sum(item["events"] for item in items if item["control"]),
        "zero_padding_reads_folded_into_quant_sources": sum(
            1 for row in rows if 0x08000 <= row["sram_read_addr"] < 0x08080 and row["sram_read_bytes"]),
        "concurrent_tracks_inside_dma_lane": track_count,
        "display_start_cycle": display_start,
        "display_cycles": core_end - display_start,
        "display_accepted_read_events": display_stats["accepted_read_events"],
        "display_accepted_read_bytes": display_stats["accepted_read_bytes"],
        "display_data_read_events": display_stats["data_read_events"],
        "display_uncovered_events": display_stats["uncovered_events"],
        "display_duplicated_or_invalid_coverage_events": display_stats["duplicated_or_invalid_coverage_events"],
        "display_missing_required_annotations": display_stats["missing_required_annotations"],
        "display_byte_coverage_mismatch": display_stats["byte_coverage_mismatch"],
        "display_concurrent_tracks_inside_dma_lane": display_track_count,
        "initial_X_Wq_read_events": display_stats["accepted_read_events"] - core_stats["accepted_read_events"],
        "initial_X_Wq_read_bytes": display_stats["accepted_read_bytes"] - core_stats["accepted_read_bytes"],
        "annotations": [
            {key: value for key, value in item.items() if key != "cycles"}
            for item in sorted(display_items, key=lambda value: (value["start"], value["key"]))
        ],
    }
    OUTPUT.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in report.items() if key != "annotations"},
                     ensure_ascii=False, indent=2))
    print(f"SRAM_READ_ANNOTATION_COVERAGE_{report['status']} path={OUTPUT}")
    if report["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
