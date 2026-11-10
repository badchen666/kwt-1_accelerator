#!/usr/bin/env python3
"""Audit the five module clock gates from a merged backward SAIF."""
import argparse
import hashlib
import json
import re
from pathlib import Path


GATES = {
    "u_mxe_clk_gate": "MXE + AB/WB",
    "u_softmax_compute_clk_gate": "Softmax tile-max/S2/entry-packer",
    "u_ln_core_clk_gate": "LN arithmetic core",
    "u_shared_quant_clk_gate": "LN/GELU shared block-buffer/entry-packer",
    "u_ffn1_clk_gate": "FFN1 + GELU stream",
}


def extract_instance(text, name):
    begin = text.index(f"(INSTANCE {name}\n")
    depth = 0
    for pos in range(begin, len(text)):
        if text[pos] == "(":
            depth += 1
        elif text[pos] == ")":
            depth -= 1
            if depth == 0:
                return text[begin:pos + 1]
    raise ValueError(f"unterminated instance {name}")


def activity(block, signal):
    match = re.search(
        rf"\({re.escape(signal)} \(T0 (\d+)\) \(T1 (\d+)\) \(TZ (\d+)\) "
        rf"\(TX (\d+)\) \(TB (\d+)\) \(TC (\d+)\)\)", block)
    if not match:
        raise ValueError(f"missing scalar SAIF activity for {signal}")
    names = ("T0", "T1", "TZ", "TX", "TB", "TC")
    return {name: int(value) for name, value in zip(names, match.groups())}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    text = args.input.read_text(encoding="utf-8")
    duration = int(re.search(r"\(DURATION (\d+)\)", text).group(1))
    clock_period_ps = 6667
    results = []
    for instance, domain in GATES.items():
        block = extract_instance(text, instance)
        enabled = activity(block, "clock_enabled")
        gated = activity(block, "gclk")
        enabled_fraction = enabled["T1"] / duration
        gated_high_fraction = gated["T1"] / duration
        # Verilator samples at half-period boundaries; reset and endpoint
        # rounding can accumulate a small difference over twelve runs.
        duty_error = abs(2 * gated_high_fraction - enabled_fraction)
        if duty_error > 1e-3:
            raise ValueError(f"{instance}: enable/gclk duty mismatch {duty_error}")
        results.append({
            "instance": instance,
            "domain": domain,
            "enabled_time_ps": enabled["T1"],
            "disabled_time_ps": enabled["T0"],
            "enabled_percent": 100 * enabled_fraction,
            "disabled_percent": 100 * (1 - enabled_fraction),
            "gclk_toggle_count": gated["TC"],
            "root_clock_toggle_count_expected": 2 * round(duration / clock_period_ps),
            "gclk_high_time_ps": gated["T1"],
            "enable_gclk_duty_consistent": True,
        })
    payload = {
        "status": "CLKGATE_SAIF_ACTIVITY_AUDIT_PASS",
        "source": str(args.input),
        "source_sha256": hashlib.sha256(args.input.read_bytes()).hexdigest(),
        "duration_ps": duration,
        "clock_period_ps": clock_period_ps,
        "clock_mhz": 150.0,
        "gate_count": len(results),
        "gates": results,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(payload, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
