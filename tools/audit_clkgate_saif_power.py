#!/usr/bin/env python3
"""Audit clock-gated twelve-layer SAIF power, area, timing and activity."""
from __future__ import annotations

import json
import re
from decimal import Decimal
from pathlib import Path

from audit_kwt1_saif_power import sha256, relative, parse_top_power

ROOT = Path(__file__).resolve().parents[1]
RESULT = ROOT / "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate"
BASELINE_SAIF = ROOT / "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer"
NEW_POWER = ROOT / "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_ideal_clock"
OLD_POWER = ROOT / "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_ideal_clock"
NEW_SYNTH = ROOT / "results/dc_full_encoder_smic40_150MHz/run_clkgate_20261110_150800"
OLD_SYNTH = ROOT / "results/dc_full_encoder_smic40_150MHz/run_20261109_212431"
SAIF_RUN = ROOT / "sim/results/kwt1_saif_clkgate_150mhz"
REFERENCE_RUN = ROOT / "sim/results/kwt1_12layer_clkgate"
ORIGINAL_RUN = ROOT / "sim/results/kwt1_12layer"


def parse_non_clock(path: Path) -> dict[str, Decimal]:
    text = path.read_text(encoding="utf-8")
    match = re.search(
        r"^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW\s*$",
        text, re.MULTILINE)
    assert match, path
    internal, switching, leakage, total = map(Decimal, match.groups())
    dynamic = Decimal(re.search(r"Total Dynamic Power\s+=\s+(\S+) mW", text).group(1))
    exact_leakage = Decimal(re.search(r"Cell Leakage Power\s+=\s+(\S+) uW", text).group(1))
    assert internal + switching == dynamic
    assert leakage == exact_leakage
    # DC's Total uses unrounded per-group values, while the printed dynamic
    # and leakage fields are rounded independently.
    assert abs(dynamic + leakage / Decimal(1000) - total) <= Decimal("0.002")
    return {
        "internal_mw": internal, "switching_mw": switching,
        "leakage_uw": leakage, "dynamic_mw": dynamic, "total_mw": total,
    }


def decimal_strings(values):
    return {key: str(value) for key, value in values.items()}


def parse_annotation(path: Path):
    text = path.read_text(encoding="utf-8")
    result = {}
    for kind in ("Nets", "Ports", "Pins"):
        match = re.search(rf"^\s*{kind}\s+(\d+)\((\d+\.\d+)%\).*?(\d+)\s*$", text, re.MULTILINE)
        assert match, (path, kind)
        annotated, percentage, total = match.groups()
        result[kind.lower()] = {
            "user_annotated": int(annotated), "total": int(total), "percentage": percentage,
        }
    return result


def main():
    manifest = json.loads((RESULT / "activity_merge_manifest.json").read_text(encoding="utf-8"))
    reference = json.loads((REFERENCE_RUN / "summary.json").read_text(encoding="utf-8"))
    original = json.loads((ORIGINAL_RUN / "summary.json").read_text(encoding="utf-8"))
    conversion = json.loads((RESULT / "kwt1_12layer_dc.json").read_text(encoding="utf-8"))
    gate_activity = json.loads((RESULT / "clkgate_activity_audit.json").read_text(encoding="utf-8"))
    assert manifest["status"] == "KWT1_12LAYER_SAIF_MERGE_PASS"
    assert reference["status"] == original["status"] == "KWT1_12LAYER_RTL_PASS"
    assert reference["totals_cycles"] == original["totals_cycles"]
    assert reference["totals_time"] == original["totals_time"]
    assert gate_activity["status"] == "CLKGATE_SAIF_ACTIVITY_AUDIT_PASS"
    assert gate_activity["gate_count"] == 5
    assert sha256(RESULT / "kwt1_12layer_rtl.saif") == manifest["merged_saif_sha256"]
    assert sha256(RESULT / "kwt1_12layer_dc.saif") == conversion["saif_sha256"]
    assert conversion["source_sha256"] == manifest["merged_saif_sha256"]

    layer_checks = []
    names = ("ln2_y_q88.hex", "ln2_entry_data.hex", "ln2_entry_scale.hex")
    for index, (layer, ref, old) in enumerate(zip(manifest["layers"], reference["layers"], original["layers"])):
        assert ref["layer"] == old["layer"] == index
        assert layer["input_sha256"] == ref["input_sha256"] == old["input_sha256"]
        for key in ("direct_core_cycles", "direct_with_initial_x_wq_cycles", "e203_doorbell_to_done_cycles", "e203_core_cycles", "e203_boot_to_complete_cycles"):
            assert ref[key] == old[key]
        saif_dir = SAIF_RUN / f"layer{index:02d}"
        ref_dir = REFERENCE_RUN / f"layer{index:02d}/direct"
        summary_path = saif_dir / "summary.json"
        assert json.loads(summary_path.read_text(encoding="utf-8")) == json.loads((ref_dir / "summary.json").read_text(encoding="utf-8"))
        assert sha256(summary_path) == layer["summary_sha256"]
        saif_path = ROOT / Path(layer["saif"])
        assert saif_path.stat().st_size > 0
        assert sha256(saif_path) == layer["saif_sha256"]
        assert layer["duration_ps"] == layer["recorded_clock_cycles"] * 6667 - 3334
        output_hashes = {}
        for name in names:
            assert (saif_dir / name).read_bytes() == (ref_dir / name).read_bytes()
            output_hashes[name] = sha256(saif_dir / name)
        layer_checks.append({"layer": index, "summary_exact_match": True, "outputs_bit_exact": output_hashes})

    assert manifest["recorded_clock_cycles"] == 728616
    assert manifest["sum_full_done_cycles"] == 728532
    assert manifest["duration_ps"] == 4857642864
    new = parse_non_clock(NEW_POWER / "reports/power_non_clock_saif.rpt")
    old = parse_non_clock(OLD_POWER / "reports/power_non_clock_saif.rpt")
    assert old == {
        "internal_mw": Decimal("76.7139"), "switching_mw": Decimal("4.0091"),
        "leakage_uw": Decimal("94.4097"), "dynamic_mw": Decimal("80.7230"),
        "total_mw": Decimal("80.8167"),
    }
    delta = old["total_mw"] - new["total_mw"]
    percent = delta / old["total_mw"] * Decimal(100)
    assert delta > 0 and Decimal("26") < percent < Decimal("27")

    for directory in (NEW_POWER, OLD_POWER):
        log = (directory / "dc.log").read_text(encoding="utf-8", errors="replace")
        assert "IDEAL_CLOCK_DISTRIBUTION_FOR_PRE_CTS_COMPARISON" in log
        assert "SAIF_READ_OK" in log and "SAIF_POWER_PASS" in log
        assert not re.search(r"^Error:", log, re.MULTILINE)
    new_log = (NEW_POWER / "dc.log").read_text(encoding="utf-8", errors="replace")
    assert len(re.findall(r"^IDEAL_GATED_CLOCK_NET=", new_log, re.MULTILINE)) == 5
    annotation = parse_annotation(NEW_POWER / "reports/saif_annotation_hier.rpt")
    old_annotation = parse_annotation(OLD_POWER / "reports/saif_annotation_hier.rpt")
    assert annotation["ports"]["percentage"] == old_annotation["ports"]["percentage"] == "100.00"
    assert "PWR-415" in (NEW_POWER / "reports/power_hier_saif.rpt").read_text(encoding="utf-8")

    area_text = (NEW_SYNTH / "reports/area.rpt").read_text(encoding="utf-8")
    old_area_text = (OLD_SYNTH / "reports/area.rpt").read_text(encoding="utf-8")
    area = Decimal(re.search(r"Total cell area:\s+(\S+)", area_text).group(1))
    old_area = Decimal(re.search(r"Total cell area:\s+(\S+)", old_area_text).group(1))
    assert old_area == Decimal("1039156.685091")
    area_delta = area - old_area
    area_percent = area_delta / old_area * Decimal(100)
    memory = (NEW_SYNTH / "reports/memory_accounting.rpt").read_text(encoding="utf-8")
    assert "RAMSP128X16_COUNT=132" in memory and "RAMTP128X16_COUNT=8" in memory
    clocks = (NEW_SYNTH / "reports/clocks.rpt").read_text(encoding="utf-8")
    for name in ("mxe_gated_clk", "softmax_compute_gated_clk", "ln_core_gated_clk", "shared_quant_gated_clk", "ffn1_gelu_gated_clk"):
        assert name in clocks
    qor = (NEW_SYNTH / "reports/qor.rpt").read_text(encoding="utf-8")
    assert "Design  WNS: 0.00  TNS: 0.00  Number of Violating Paths: 0" in qor
    assert "Design (Hold)  WNS: 0.00  TNS: 0.00  Number of Violating Paths: 0" in qor

    core_us = Decimal("374.253333")
    e203_us = Decimal("386.7")
    energy = {
        "core_microseconds": str(core_us), "e203_microseconds": str(e203_us),
        "old_core_uj": str(old["total_mw"] * core_us / 1000),
        "new_core_uj": str(new["total_mw"] * core_us / 1000),
        "old_e203_uj": str(old["total_mw"] * e203_us / 1000),
        "new_e203_uj": str(new["total_mw"] * e203_us / 1000),
        "scope": "priced non-clock-distribution groups only",
    }
    raw = parse_top_power(RESULT / "reports/power_hier_saif.rpt")
    assert raw["total_mw"] == Decimal("487.136")
    assert "clock_network  -3.8096e-01" in (RESULT / "reports/power_saif.rpt").read_text(encoding="utf-8")

    summary = {
        "status": "KWT1_12LAYER_CLKGATE_POWER_AUDIT_PASS",
        "top": "dma_parallel_top",
        "primary_metric": "DC report_power groups memory+register+combinational+sequential+io_pad+black_box; clock_network excluded for both pre-CTS netlists",
        "checks": {
            "twelve_summaries_and_ln2_outputs_bit_exact": True,
            "all_functional_and_e203_cycles_unchanged": True,
            "saif_hashes_and_duration_valid": True,
            "five_real_gate_activity_intervals_valid": True,
            "five_generated_clocks_constrained": True,
            "memory_counts_132_ramsp_8_ramtp": True,
            "setup_and_hold_zero_violations_in_qor": True,
            "power_and_energy_independently_recalculated": True,
            "raw_clock_network_result_rejected": True,
        },
        "activity": {
            "duration_ps": manifest["duration_ps"], "recorded_clock_cycles": 728616,
            "sum_full_done_cycles": 728532, "reset_cycles": 84,
            "merged_saif_sha256": manifest["merged_saif_sha256"],
            "dc_saif_sha256": conversion["saif_sha256"],
            "new_direct_annotation": annotation, "old_direct_annotation": old_annotation,
            "remaining_activity": "DC propagated/default; not direct full-node measurement",
            "gates": gate_activity["gates"],
        },
        "power": {
            "old_non_clock": decimal_strings(old), "new_non_clock": decimal_strings(new),
            "saving_mw": str(delta), "saving_percent": str(percent),
            "old_report": relative(OLD_POWER / "reports/power_non_clock_saif.rpt"),
            "new_report": relative(NEW_POWER / "reports/power_non_clock_saif.rpt"),
            "raw_new_total_including_unreliable_clock_network_mw": str(raw["total_mw"]),
            "raw_result_status": "REJECTED: pre-CTS high-fanout clock nets and negative clock internal power are not a valid total-power comparison",
        },
        "area": {
            "old_um2": str(old_area), "new_um2": str(area),
            "delta_um2": str(area_delta), "delta_percent": str(area_percent),
            "ramsp128x16": 132, "ramtp128x16": 8,
        },
        "timing": {"clock_mhz": 150, "setup_violating_paths": 0, "hold_violating_paths": 0, "signoff": False},
        "energy": energy,
        "layers": layer_checks,
    }
    output = RESULT / "verification_summary.json"
    output.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({
        "status": summary["status"], "old_mw": str(old["total_mw"]), "new_mw": str(new["total_mw"]),
        "saving_mw": str(delta), "saving_percent": f"{percent:.6f}",
        "area_delta_percent": f"{area_percent:.6f}", "output": relative(output),
    }, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
