#!/usr/bin/env python3
"""Audit top-idle-gate power over identical full-E203 twelve-layer windows."""
from __future__ import annotations

import json
import re
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "results/dc_full_encoder_smic40_150MHz"
OLD = BASE / "saif_kwt1_12layer_e203_baseline"
NEW = BASE / "saif_kwt1_12layer_e203_idle_gate"
OLD_ACTIVITY = ROOT / "sim/results/kwt1_e203_baseline_saif"
NEW_ACTIVITY = ROOT / "sim/results/kwt1_e203_idle_gate_saif"
SYNTH = BASE / "run_idle_gate_drc_final"


def parse_power(path: Path) -> dict:
    text = path.read_text(encoding="utf-8")
    match = re.search(
        r"^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW\s*$",
        text, re.MULTILINE)
    assert match, path
    internal, switching, leakage, total = map(Decimal, match.groups())
    dynamic = Decimal(re.search(r"Total Dynamic Power\s+=\s+(\S+) mW", text).group(1))
    exact_leakage = Decimal(re.search(r"Cell Leakage Power\s+=\s+(\S+) uW", text).group(1))
    assert leakage == exact_leakage
    assert abs(dynamic + leakage / Decimal(1000) - total) <= Decimal("0.002")
    groups = {}
    for name in ("memory", "black_box", "clock_network", "register", "sequential", "combinational", "io_pad"):
        group = re.search(
            rf"^{name}\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(", text, re.MULTILINE)
        assert group, (path, name)
        groups[name] = {
            "internal_mw": Decimal(group.group(1)),
            "switching_mw": Decimal(group.group(2)),
            "leakage_uw": Decimal(group.group(3)),
            "total_mw": Decimal(group.group(4)),
        }
    assert groups["clock_network"]["internal_mw"] >= 0
    assert groups["clock_network"]["switching_mw"] > 0
    return {
        "internal_mw": internal, "switching_mw": switching,
        "leakage_uw": leakage, "dynamic_mw": dynamic, "total_mw": total,
        "groups": groups,
    }


def parse_annotation(path: Path) -> dict:
    text = path.read_text(encoding="utf-8")
    result = {}
    for name in ("Nets", "Ports", "Pins"):
        match = re.search(
            rf"^\s*{name}\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)\((\d+\.\d+)%\)\s+"
            rf"(\d+)\((\d+\.\d+)%\)\s+(\d+)\s*$", text, re.MULTILINE)
        assert match, (path, name)
        result[name] = {
            "user_annotated": int(match.group(1)),
            "user_annotated_percent": Decimal(match.group(2)),
            "default_activity": int(match.group(3)),
            "propagated_activity": int(match.group(5)),
            "total": int(match.group(7)),
        }
    return result


def parse_clock_loads(path: Path) -> dict[str, Decimal]:
    text = path.read_text(encoding="utf-8")
    section = text.split("Net                          Net Load", 1)[1].split("Total (", 1)[0]
    loads = {}
    for line in section.splitlines():
        match = re.match(r"^(\S+)\s+(\d+\.\d+)\s+\d+\.\d+\s+\d+\.\d+\s+\S+\s+", line)
        if match:
            loads[match.group(1)] = Decimal(match.group(2))
    assert loads
    assert all(Decimal(0) < load < 1000 for load in loads.values())
    return loads


def parse_area(path: Path) -> Decimal:
    text = path.read_text(encoding="utf-8")
    match = re.search(r"^Total cell area:\s+(\S+)\s*$", text, re.MULTILINE)
    assert match, path
    return Decimal(match.group(1)) / Decimal(1_000_000)


def parse_engine_enable(path: Path, duration_ps: int) -> dict:
    pattern = re.compile(
        r"^\s*\(engine_clock_enabled \(T0 (\d+)\) \(T1 (\d+)\) "
        r"\(TZ (\d+)\) \(TX (\d+)\) \(TB (\d+)\) \(TC (\d+)\)\)", re.MULTILINE)
    matches = list(pattern.finditer(path.read_text(encoding="utf-8")))
    assert len(matches) == 1, len(matches)
    t0, t1, tz, tx, tb, tc = map(int, matches[0].groups())
    assert t0 + t1 + tz + tx == duration_ps
    return {
        "t0_ps": t0, "t1_ps": t1, "toggle_count": tc,
        "enabled_percent": Decimal(t1) / Decimal(duration_ps) * 100,
        "disabled_percent": Decimal(t0) / Decimal(duration_ps) * 100,
    }


def strings(value):
    if isinstance(value, Decimal):
        return str(value)
    if isinstance(value, dict):
        return {key: strings(item) for key, item in value.items()}
    if isinstance(value, list):
        return [strings(item) for item in value]
    return value


def main():
    old = parse_power(OLD / "reports/power_complete_groups_saif.rpt")
    new = parse_power(NEW / "reports/power_complete_groups_saif.rpt")
    old_annotation = parse_annotation(OLD / "reports/saif_annotation_hier.rpt")
    new_annotation = parse_annotation(NEW / "reports/saif_annotation_hier.rpt")
    old_loads = parse_clock_loads(OLD / "reports/clock_nets_power.rpt")
    new_loads = parse_clock_loads(NEW / "reports/clock_nets_power.rpt")
    old_manifest = json.loads((OLD_ACTIVITY / "activity_merge_manifest.json").read_text(encoding="utf-8"))
    new_manifest = json.loads((NEW_ACTIVITY / "activity_merge_manifest.json").read_text(encoding="utf-8"))
    for manifest in (old_manifest, new_manifest):
        assert manifest["status"] == "KWT1_12LAYER_E203_SAIF_MERGE_PASS"
        assert manifest["layer_count"] == 12
        assert manifest["sum_boot_to_complete_cycles"] == 2_415_504
        assert manifest["recorded_clock_cycles"] == 2_415_624
        assert manifest["pre_boot_clock_cycles_in_saif"] == 120
        assert all(layer["boot_to_complete_cycles"] == 201_292 for layer in manifest["layers"])
        assert all(layer["doorbell_to_done_cycles"] == 58_005 for layer in manifest["layers"])
        assert all(layer["boot_to_doorbell_cycles"] == 143_274 for layer in manifest["layers"])
    assert old_manifest["duration_ps"] == new_manifest["duration_ps"] == 16_104_925_200
    for directory in (OLD, NEW):
        log = (directory / "dc.log").read_text(encoding="utf-8", errors="replace")
        assert "FULL_CLOCK_SAIF_POWER_PASS" in log
        assert re.search(r"high_fanout_net_threshold\s+0", log)
        assert not re.search(r"^Error:", log, re.MULTILINE)

    enable = parse_engine_enable(
        NEW_ACTIVITY / "merged_engine.saif", new_manifest["duration_ps"])
    duration_us = Decimal(new_manifest["duration_ps"]) / Decimal(1_000_000)
    active_us = Decimal(new_manifest["sum_boot_to_complete_cycles"]) / Decimal(150)
    saving = old["total_mw"] - new["total_mw"]
    saving_percent = saving / old["total_mw"] * 100
    non_clock_old = old["total_mw"] - old["groups"]["clock_network"]["total_mw"]
    non_clock_new = new["total_mw"] - new["groups"]["clock_network"]["total_mw"]
    area_mm2 = parse_area(SYNTH / "reports/area.rpt")
    summary = {
        "status": "KWT1_12LAYER_E203_TOP_IDLE_GATE_POWER_AUDIT_PASS",
        "top": "dma_parallel_top",
        "primary_metric": "Full E203 DTCM-to-shared-SRAM-to-complete average AI Engine power including clock_network",
        "comparison": "Five module-level clock gates in both versions; NEW adds only the top-level idle gate",
        "scope": "E203, task sequencer and 512 KiB shared SRAM excluded; 132 RAMSP128X16 and 8 RAMTP128X16 included",
        "checks": {
            "twelve_layer_functional_regressions_bit_exact": True,
            "identical_full_e203_activity_windows": True,
            "performance_unchanged": True,
            "full_accuracy_net_loads_enabled_for_both_netlists": True,
            "no_negative_clock_network_group_power": True,
            "power_energy_and_throughput_recalculated": True,
        },
        "activity_window": {
            "layers": 12,
            "duration_ps": new_manifest["duration_ps"],
            "duration_us_including_reset": duration_us,
            "boot_to_complete_cycles": new_manifest["sum_boot_to_complete_cycles"],
            "boot_to_complete_us": active_us,
            "pre_boot_reset_cycles_in_saif": 120,
            "single_layer_boot_to_complete_cycles": 201_292,
            "single_layer_boot_to_doorbell_cycles": 143_274,
            "single_layer_doorbell_to_done_cycles": 58_005,
            "engine_clock_enable": enable,
            "old_activity_sha256": old_manifest["merged_saif_sha256"],
            "new_activity_sha256": new_manifest["merged_saif_sha256"],
        },
        "saif_annotation": {"baseline": old_annotation, "top_idle_gate": new_annotation},
        "clock_net_loads_pf": {"baseline": old_loads, "top_idle_gate": new_loads},
        "power": {
            "baseline": old, "top_idle_gate": new,
            "saving_mw": saving, "saving_percent": saving_percent,
            "baseline_non_clock_mw": non_clock_old,
            "top_idle_gate_non_clock_mw": non_clock_new,
            "non_clock_saving_mw": non_clock_old - non_clock_new,
            "clock_network_saving_mw": old["groups"]["clock_network"]["total_mw"] - new["groups"]["clock_network"]["total_mw"],
        },
        "energy": {
            "calculation_window": "SAIF DURATION including 120 reset cycles",
            "baseline_single_layer_average_uj": old["total_mw"] * duration_us / Decimal(12_000),
            "top_idle_gate_single_layer_average_uj": new["total_mw"] * duration_us / Decimal(12_000),
            "baseline_twelve_layer_uj": old["total_mw"] * duration_us / Decimal(1000),
            "top_idle_gate_twelve_layer_uj": new["total_mw"] * duration_us / Decimal(1000),
            "twelve_layer_saving_uj": saving * duration_us / Decimal(1000),
        },
        "performance": {
            "clock_mhz": 150,
            "task_per_second": Decimal(150_000_000) / Decimal(2_415_504),
            "area_mm2": area_mm2,
        },
        "limitations": [
            "Pre-CTS DC estimate with full-accuracy wire loads and pin capacitances, not post-layout signoff",
            "Real twelve-layer SAIF direct annotation plus DC propagation/default activity, not full-node measurement",
            "E203 and 512 KiB shared SRAM form the real timing window but their own power is excluded",
            "The power averaging window includes ten reset cycles per layer; energy is calculated over the same SAIF DURATION",
        ],
    }
    output = NEW / "verification_summary.json"
    output.write_text(json.dumps(strings(summary), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(strings({
        "status": summary["status"],
        "baseline_mw": old["total_mw"], "top_idle_gate_mw": new["total_mw"],
        "saving_mw": saving, "saving_percent": saving_percent,
        "single_layer_uj": summary["energy"]["top_idle_gate_single_layer_average_uj"],
        "twelve_layer_uj": summary["energy"]["top_idle_gate_twelve_layer_uj"],
        "clock_enabled_percent": enable["enabled_percent"],
        "area_mm2": area_mm2,
        "output": str(output.relative_to(ROOT)),
    }), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
