#!/usr/bin/env python3
"""Independently audit the twelve-layer RTL SAIF power result."""
from __future__ import annotations

import hashlib
import json
import re
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESULT = ROOT / "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer"
BASELINE = ROOT / "results/dc_full_encoder_smic40_150MHz/run_20261109_212431"
SAIF_RUN = ROOT / "sim/results/kwt1_saif_150mhz"
REFERENCE_RUN = ROOT / "sim/results/kwt1_12layer"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def relative(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def parse_top_power(path: Path) -> dict[str, Decimal]:
    text = path.read_text(encoding="utf-8")
    match = re.search(
        r"^dma_parallel_top\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+100\.0\s*$",
        text,
        re.MULTILINE,
    )
    if not match:
        raise AssertionError(f"Top-level power row not found: {path}")
    switching, internal, leakage_uw, total = map(Decimal, match.groups())
    return {
        "switching_mw": switching,
        "internal_mw": internal,
        "leakage_uw": leakage_uw,
        "total_mw": total,
    }


def decimal_strings(values: dict[str, Decimal]) -> dict[str, str]:
    return {key: str(value) for key, value in values.items()}


def main() -> None:
    manifest = json.loads((RESULT / "activity_merge_manifest.json").read_text(encoding="utf-8"))
    reference = json.loads((REFERENCE_RUN / "summary.json").read_text(encoding="utf-8"))
    dc_conversion = json.loads((RESULT / "kwt1_12layer_dc.json").read_text(encoding="utf-8"))

    assert manifest["status"] == "KWT1_12LAYER_SAIF_MERGE_PASS"
    assert reference["status"] == "KWT1_12LAYER_RTL_PASS"
    assert manifest["layer_count"] == len(manifest["layers"]) == len(reference["layers"]) == 12
    assert manifest["clock_period_ps"] == 6667

    layer_checks = []
    output_names = ("ln2_y_q88.hex", "ln2_entry_data.hex", "ln2_entry_scale.hex")
    for index, (layer, ref_layer) in enumerate(zip(manifest["layers"], reference["layers"])):
        assert ref_layer["layer"] == index
        assert layer["input_sha256"] == ref_layer["input_sha256"]
        assert layer["direct_core_cycles"] == ref_layer["direct_core_cycles"]
        assert layer["direct_with_initial_x_wq_cycles"] == ref_layer["direct_with_initial_x_wq_cycles"]

        saif_dir = SAIF_RUN / f"layer{index:02d}"
        reference_dir = REFERENCE_RUN / f"layer{index:02d}/direct"
        saif_summary_path = saif_dir / "summary.json"
        reference_summary_path = reference_dir / "summary.json"
        saif_summary = json.loads(saif_summary_path.read_text(encoding="utf-8"))
        reference_summary = json.loads(reference_summary_path.read_text(encoding="utf-8"))
        assert saif_summary == reference_summary
        assert sha256(saif_summary_path) == layer["summary_sha256"]
        assert sha256(reference_summary_path) == layer["summary_sha256"]

        saif_path = ROOT / Path(layer["saif"])
        assert saif_path.stat().st_size > 0
        actual_saif_hash = sha256(saif_path)
        assert actual_saif_hash == layer["saif_sha256"]
        assert layer["duration_ps"] == (
            layer["recorded_clock_cycles"] * manifest["clock_period_ps"] - 3334
        )

        output_hashes = {}
        for name in output_names:
            generated = saif_dir / name
            expected = reference_dir / name
            assert generated.read_bytes() == expected.read_bytes()
            output_hashes[name] = sha256(generated)

        layer_checks.append({
            "layer": index,
            "input_sha256_match": True,
            "summary_exact_match": True,
            "saif_nonempty": True,
            "saif_sha256": actual_saif_hash,
            "ln2_outputs_bit_exact": output_hashes,
        })

    assert manifest["duration_ps"] == sum(x["duration_ps"] for x in manifest["layers"])
    assert manifest["recorded_clock_cycles"] == sum(x["recorded_clock_cycles"] for x in manifest["layers"])
    assert manifest["sum_full_done_cycles"] == sum(x["full_done_cycle"] for x in manifest["layers"])
    assert manifest["reset_clock_cycles_excluded_from_full_done"] == 84
    assert manifest["recorded_clock_cycles"] - manifest["sum_full_done_cycles"] == 84
    # Each per-layer SAIF interval ends one 3334 ps half-period before the tick-count product.
    assert manifest["duration_ps"] == (
        manifest["recorded_clock_cycles"] * manifest["clock_period_ps"] - 12 * 3334
    )

    merged_path = RESULT / "kwt1_12layer_rtl.saif"
    dc_saif_path = RESULT / "kwt1_12layer_dc.saif"
    assert sha256(merged_path) == manifest["merged_saif_sha256"]
    assert dc_conversion["source_sha256"] == manifest["merged_saif_sha256"]
    assert sha256(dc_saif_path) == dc_conversion["saif_sha256"]
    assert dc_conversion["root_instance"] == "dma_parallel_top"

    power = parse_top_power(RESULT / "reports/power_hier_saif.rpt")
    baseline = parse_top_power(BASELINE / "reports/power_hier.rpt")
    assert power == {
        "switching_mw": Decimal("94.894"),
        "internal_mw": Decimal("76.741"),
        "leakage_uw": Decimal("94.741"),
        "total_mw": Decimal("171.730"),
    }
    assert baseline["total_mw"] == Decimal("155.564")
    delta_mw = power["total_mw"] - baseline["total_mw"]
    delta_percent = delta_mw / baseline["total_mw"] * Decimal("100")
    dynamic_mw = power["switching_mw"] + power["internal_mw"]
    assert delta_mw == Decimal("16.166")
    assert dynamic_mw == Decimal("171.635")

    exact_power_text = (RESULT / "reports/power_saif.rpt").read_text(encoding="utf-8")
    exact_dynamic = Decimal(re.search(r"Total Dynamic Power\s+=\s+(\S+) mW", exact_power_text).group(1))
    exact_leakage = Decimal(re.search(r"Cell Leakage Power\s+=\s+(\S+) uW", exact_power_text).group(1))
    assert exact_dynamic == Decimal("171.6353")
    assert exact_leakage == Decimal("94.7405")

    annotation_text = (RESULT / "reports/saif_annotation_hier.rpt").read_text(encoding="utf-8")
    annotation = {}
    for kind in ("Nets", "Ports", "Pins"):
        match = re.search(
            rf"^\s*{kind}\s+(\d+)\((\d+\.\d+)%\).*?(\d+)\s*$",
            annotation_text,
            re.MULTILINE,
        )
        assert match, kind
        annotated, percentage, total = match.groups()
        annotation[kind.lower()] = {
            "user_annotated": int(annotated),
            "total": int(total),
            "percentage": percentage,
        }
    assert annotation == {
        "nets": {"user_annotated": 67438, "total": 295952, "percentage": "22.79"},
        "ports": {"user_annotated": 5869, "total": 5869, "percentage": "100.00"},
        "pins": {"user_annotated": 301699, "total": 1065269, "percentage": "28.32"},
    }

    dc_log = (RESULT / "dc.log").read_text(encoding="utf-8", errors="replace")
    assert "SAIF_READ_OK" in dc_log
    assert "SAIF_POWER_PASS" in dc_log
    assert not re.search(r"^Error:", dc_log, re.MULTILINE)
    assert "PWR-12" not in dc_log
    unannotated_sequential_warning = "PWR-415" in (RESULT / "reports/power_hier_saif.rpt").read_text(encoding="utf-8")
    assert unannotated_sequential_warning

    summary = {
        "status": "KWT1_12LAYER_SAIF_POWER_AUDIT_PASS",
        "top": "dma_parallel_top",
        "layer_count": 12,
        "reference_regression_status": reference["status"],
        "checks": {
            "twelve_input_hashes_match_reference": True,
            "twelve_run_summaries_exact_match_reference": True,
            "twelve_saif_files_nonempty_and_hash_match": True,
            "three_ln2_outputs_per_layer_bit_exact": True,
            "merged_saif_duration_and_cycle_relation_valid": True,
            "merged_and_dc_saif_hashes_match": True,
            "dc_success_markers_present": True,
            "dc_error_lines_absent": True,
            "power_totals_independently_recalculated": True,
        },
        "activity": {
            "duration_ps": manifest["duration_ps"],
            "recorded_clock_cycles": manifest["recorded_clock_cycles"],
            "sum_full_done_cycles": manifest["sum_full_done_cycles"],
            "reset_clock_cycles_excluded_from_full_done": 84,
            "per_layer_saif_half_period_offset_ps": 3334,
            "merged_saif": relative(merged_path),
            "merged_saif_sha256": manifest["merged_saif_sha256"],
            "dc_saif": relative(dc_saif_path),
            "dc_saif_sha256": dc_conversion["saif_sha256"],
            "direct_annotation": annotation,
            "remaining_activity": "DC propagated/default activity; not direct full-node measurement",
            "unannotated_sequential_outputs_warning": unannotated_sequential_warning,
        },
        "power": {
            "saif_hierarchy": decimal_strings(power),
            "dynamic_from_rounded_hierarchy_mw": str(dynamic_mw),
            "exact_dynamic_mw": str(exact_dynamic),
            "exact_leakage_uw": str(exact_leakage),
            "vectorless_baseline_total_mw": str(baseline["total_mw"]),
            "delta_mw": str(delta_mw),
            "delta_percent": str(delta_percent),
            "delta_percent_rounded": "10.39",
            "primary_report": "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer/reports/power_hier_saif.rpt",
            "baseline_report_preserved": "results/dc_full_encoder_smic40_150MHz/run_20261109_212431/reports/power_hier.rpt",
        },
        "layers": layer_checks,
    }
    output = RESULT / "verification_summary.json"
    output.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({
        "status": summary["status"],
        "total_mw": str(power["total_mw"]),
        "delta_mw": str(delta_mw),
        "delta_percent": f"{delta_percent:.6f}",
        "output": relative(output),
    }, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
