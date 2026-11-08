#!/usr/bin/env python3
"""Run and verify the packaged single-layer Attention regression.

Return code 0 means the migrated RTL reproduces the frozen 128-entry S-FIFO
baseline. The legacy dual-reciprocal performance gate is reported separately.
"""

import argparse
import filecmp
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def normalized_report(path):
    with path.open("r", encoding="utf-8") as stream:
        report = json.load(stream)
    report.pop("model", None)
    report.pop("input", None)
    return report


def require(condition, message, failures):
    if not condition:
        failures.append(message)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", default=str(ROOT / "build/verilator/Vdma_parallel_top"))
    parser.add_argument("--input", default="data/kwt1_layer0_attention.bin")
    parser.add_argument("--output", default="results/attention_results.json")
    parser.add_argument("--baseline", default="baseline/sfifo128_attention_results.json")
    parser.add_argument("--p-baseline", default="baseline/sfifo128_s4_p_entries.bin")
    args = parser.parse_args()

    output = ROOT / args.output
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [args.simulator, args.input, args.output]
    try:
        completed = subprocess.run(
            command, cwd=ROOT, text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, timeout=300, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise SystemExit(f"ATTENTION_EXECUTION_ERROR: {error}")

    log_path = ROOT / "results/attention_run.log"
    log_path.write_text(completed.stdout, encoding="utf-8")
    print(completed.stdout, end="")
    if completed.returncode not in (0, 2) or not output.is_file():
        raise SystemExit(f"ATTENTION_EXECUTION_FAIL: return code {completed.returncode}")

    report = json.loads(output.read_text(encoding="utf-8"))
    summary = report["summary"]
    softmax = report["softmax_rtl"]
    failures = []
    require(report["golden_tensor_max_abs"] < 1.0e-4, "golden tensor mismatch", failures)
    for tensor, metrics in report["error_rtl_vs_packed_cpp"].items():
        require(metrics["relative_l2"] < 1.0e-3, f"RTL/{tensor} packed-model error", failures)
    require(summary["quantizer_real_blocks"] == 652, "real quantizer block count", failures)
    require(summary["quantizer_padding_blocks"] == 4, "padding quantizer block count", failures)
    require(summary["quantizer_max_outstanding"] == 2, "quantizer outstanding", failures)
    require(summary["adapter_buffer_fills"] == 4, "adapter fill count", failures)
    require(summary["direct_quant_buffer_fills"] == 3, "direct quantizer fill count", failures)
    require(summary["softmax_entries"] == 100, "Softmax Entry count", failures)
    require(softmax["bank0_entries"] == 100 and softmax["bank1_entries"] == 0,
            "Softmax destination banks", failures)
    require(summary["p_shared_sram_bytes"] == 0, "P shared-SRAM traffic", failures)
    require(summary["p_lo_ready_before_qk_end"] == 1, "P_lo readiness", failures)
    require(summary["p_hi_ready_before_pv_lo_end"] == 1, "P_hi readiness", failures)
    require(summary["final_output_dma_readback_bit_exact"] is True, "final DMA readback", failures)

    baseline = ROOT / args.baseline
    if normalized_report(baseline) != normalized_report(output):
        failures.append(f"JSON differs from frozen baseline {baseline}")
    p_entries = ROOT / "results/s4_p_entries.bin"
    p_baseline = ROOT / args.p_baseline
    if not p_entries.is_file() or not filecmp.cmp(p_entries, p_baseline, shallow=False):
        failures.append(f"P Entries differ from frozen baseline {p_baseline}")

    if failures:
        for failure in failures:
            print(f"REGRESSION_ERROR: {failure}", file=sys.stderr)
        raise SystemExit("PACKAGED_ATTENTION_REGRESSION_FAIL")

    print("PACKAGED_ATTENTION_REGRESSION_PASS: numerical, protocol, cycle and P-Entry results match the 128-entry baseline")
    if report["status"] == "FAIL":
        print(
            "LEGACY_S4_PERFORMANCE_GATE_FAIL: "
            f"max Group II={softmax['max_group_ii']} (>50), "
            f"QK credit stalls={softmax['qk_credit_stalls']} (nonzero); "
            "the single-shared-reciprocal configuration is retained"
        )


if __name__ == "__main__":
    main()
