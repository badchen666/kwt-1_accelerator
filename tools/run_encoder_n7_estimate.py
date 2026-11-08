#!/usr/bin/env python3
"""N7 single-Encoder cycle estimate using measured N6 and the frozen post-E0 model.

This is not complete-Encoder RTL.  Attention through Wc prefetch, Wc/LN1 and the
four LN implementation variants use measured N6 results.  FFN1/GELU/FFN2/LN2
retain the earlier scheduling-model assumptions; no arithmetic accuracy claim is
made for those unimplemented stages.
"""
from __future__ import annotations

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESULTS = ROOT / "vxe_design" / "results"
OUT = RESULTS / "encoder_n7"
GROUPS = 25
FFN_CYCLES_PER_GROUP = 128
ENTRY_BYTES = 132
READ_BYTES_PER_CYCLE = 32
G_LO_ENTRIES = 128
W2_ENTRIES = 128
MEASURED_CORE_PREFIX_TO_WC = 7113
FREQUENCY_MHZ = 150

CONFIGS = {
    "baseline": RESULTS / "encoder_n6",
    "rsqrt_ii8": RESULTS / "encoder_n7_ii8",
    "rsqrt_x4": RESULTS / "encoder_n7_x4",
    "lane4": RESULTS / "encoder_n7_lane4",
}


def load_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def ceil_div(value: int, divisor: int) -> int:
    return (value + divisor - 1) // divisor


def estimate(name: str, directory: Path) -> dict:
    n6 = load_json(directory / "summary.json")
    timeline = load_json(directory / "timeline.json")
    golden = load_json(directory / "independent_numeric_check.json")
    wc_start = timeline["wc_start"]
    groups = timeline["groups"]
    if len(groups) != GROUPS or n6["entries"] != 50:
        raise ValueError(f"{name}: incomplete measured N6 timeline")
    if golden["status"] != "PASS":
        raise ValueError(f"{name}: independent numeric golden did not pass")

    first_group_entry_latency = groups[0]["entry_last"] - wc_start
    wc_cycles = n6["wc_cycles"]
    ffn1_start = wc_cycles
    ffn1_group23_done = ffn1_start + 24 * FFN_CYCLES_PER_GROUP
    ffn1_done = ffn1_start + GROUPS * FFN_CYCLES_PER_GROUP
    transfer_cycles = ceil_div(G_LO_ENTRIES * ENTRY_BYTES, READ_BYTES_PER_CYCLE)
    w2_ready = wc_cycles + ceil_div(W2_ENTRIES * ENTRY_BYTES, READ_BYTES_PER_CYCLE)
    g_lo_ready = ffn1_group23_done + transfer_cycles
    ffn2_start = max(ffn1_done, g_lo_ready, w2_ready)
    ffn2_done = ffn2_start + GROUPS * FFN_CYCLES_PER_GROUP

    # Conservative LN2 assumption: the final four-row group is first completed
    # by FFN2, then incurs the measured first-group N6 input-to-Entry latency.
    # A future streaming FFN2/LN2 implementation may hide part of this tail.
    ln2_done = ffn2_done + first_group_entry_latency
    post_wc_cycles = ln2_done
    full_cycles = MEASURED_CORE_PREFIX_TO_WC + post_wc_cycles

    entry_intervals = [groups[i]["entry_last"] - groups[i - 1]["entry_last"]
                       for i in range(1, GROUPS)]
    ln1_ready_before_use = all(
        groups[g]["entry_last"] - wc_start <= ffn1_start + g * FFN_CYCLES_PER_GROUP
        for g in range(GROUPS)
    )
    if not ln1_ready_before_use:
        raise ValueError(f"{name}: LN1 would backpressure the modeled FFN1 schedule")
    if max(entry_intervals) != n6["max_group_entry_interval"]:
        raise ValueError(f"{name}: inconsistent measured Entry interval")

    streaming_tail = groups[0]["entry_last"] - groups[0]["residual_last"]
    streaming_full_cycles = MEASURED_CORE_PREFIX_TO_WC + ffn2_done + streaming_tail
    return {
        "status": "MODEL_PASS",
        "scope": "single-Encoder estimate, not complete-Encoder RTL",
        "measured_inputs": {
            "n6_summary": str(directory / "summary.json"),
            "n6_timeline": str(directory / "timeline.json"),
            "independent_golden": golden["status"],
            "core_prefix_to_wc_cycles": MEASURED_CORE_PREFIX_TO_WC,
            "wc_cycles": wc_cycles,
            "wc_and_ln1_drain_cycles": n6["n6_wc_and_drain_cycles"],
            "first_group_entry_latency_cycles": first_group_entry_latency,
            "max_group_entry_interval_cycles": max(entry_intervals),
            "wc_credit_stalls": n6["wc_credit_stalls"],
        },
        "model_assumptions": {
            "ffn1_ffn2_cycles_per_four_row_group": FFN_CYCLES_PER_GROUP,
            "ffn1_gelu_included_in_group_occupancy": True,
            "shared_sram_read_bytes_per_cycle": READ_BYTES_PER_CYCLE,
            "activation_entry_bytes": ENTRY_BYTES,
            "g_lo_and_w2_transfer_cycles_each": transfer_cycles,
            "x1_group_dma_hidden_by_128_cycle_ffn1_occupancy": True,
            "ln2_policy": "conservative whole-group completion then measured N6 first-group Entry latency",
        },
        "events_relative_to_wc": {
            "ffn1_start": ffn1_start,
            "ffn1_group23_done": ffn1_group23_done,
            "ffn1_done": ffn1_done,
            "w2_ready": w2_ready,
            "g_lo_ready": g_lo_ready,
            "ffn2_start": ffn2_start,
            "ffn2_done": ffn2_done,
            "ln2_done": ln2_done,
        },
        "single_encoder_estimate": {
            "post_wc_cycles": post_wc_cycles,
            "full_cycles": full_cycles,
            "microseconds_at_150mhz": full_cycles / FREQUENCY_MHZ,
            "streaming_ln2_tail_sensitivity_cycles": streaming_full_cycles,
            "streaming_ln2_tail_sensitivity_microseconds": streaming_full_cycles / FREQUENCY_MHZ,
        },
        "limitations": [
            "FFN1, GELU, FFN2 and LN2 RTL are not implemented or measured here.",
            "The measured Attention prefix ends at Wc start; it is not a new full-Attention regression.",
            "The LN2 tail is a scheduling assumption; the streaming sensitivity is not RTL either.",
            "No complete-Encoder or twelve-layer numerical accuracy claim is made.",
        ],
    }


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    results = {name: estimate(name, path) for name, path in CONFIGS.items()}
    for name, result in results.items():
        (OUT / f"{name}.json").write_text(
            json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    baseline = results["baseline"]["single_encoder_estimate"]["full_cycles"]
    summary = {
        "status": "MODEL_PASS",
        "scope": "N7 model estimates only; measured N6 must not be confused with complete-Encoder RTL",
        "configurations": {
            name: {
                "full_cycles": result["single_encoder_estimate"]["full_cycles"],
                "microseconds_at_150mhz": result["single_encoder_estimate"]["microseconds_at_150mhz"],
                "delta_from_baseline_cycles": result["single_encoder_estimate"]["full_cycles"] - baseline,
                "streaming_tail_sensitivity_cycles": result["single_encoder_estimate"]["streaming_ln2_tail_sensitivity_cycles"],
            }
            for name, result in results.items()
        },
    }
    (OUT / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
