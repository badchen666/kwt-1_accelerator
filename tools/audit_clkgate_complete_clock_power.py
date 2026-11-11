#!/usr/bin/env python3
"""Audit complete pre-CTS AI Engine power, including clock distribution."""
from __future__ import annotations

import json
import re
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "results/dc_full_encoder_smic40_150MHz"
OLD = BASE / "saif_kwt1_12layer_complete_clock"
NEW = BASE / "saif_kwt1_12layer_clkgate_complete_clock"
PREVIOUS = BASE / "saif_kwt1_12layer_clkgate/verification_summary.json"


def parse_power(path: Path) -> dict[str, Decimal]:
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


def strings(value):
    if isinstance(value, Decimal):
        return str(value)
    if isinstance(value, dict):
        return {key: strings(item) for key, item in value.items()}
    if isinstance(value, list):
        return [strings(item) for item in value]
    return value


def main():
    previous = json.loads(PREVIOUS.read_text(encoding="utf-8"))
    assert previous["status"] == "KWT1_12LAYER_CLKGATE_POWER_AUDIT_PASS"
    assert all(previous["checks"].values())
    # Use the explicit group report: its group Total is the consistent sum of
    # non-clock groups plus clock_network and avoids top-level display rounding.
    old = parse_power(OLD / "reports/power_complete_groups_saif.rpt")
    new = parse_power(NEW / "reports/power_complete_groups_saif.rpt")
    old_loads = parse_clock_loads(OLD / "reports/clock_nets_power.rpt")
    new_loads = parse_clock_loads(NEW / "reports/clock_nets_power.rpt")
    assert set(old_loads) == {"clk"}
    assert len(new_loads) == 6
    for directory in (OLD, NEW):
        log = (directory / "dc.log").read_text(encoding="utf-8", errors="replace")
        assert "high_fanout_net_threshold" in log
        assert re.search(r"high_fanout_net_threshold\s+0", log)
        assert "FULL_CLOCK_SAIF_POWER_PASS" in log
        assert not re.search(r"^Error:", log, re.MULTILINE)

    old_non_clock = Decimal(previous["power"]["old_non_clock"]["total_mw"])
    new_non_clock = Decimal(previous["power"]["new_non_clock"]["total_mw"])
    assert old_non_clock + old["groups"]["clock_network"]["total_mw"] == old["total_mw"]
    assert new_non_clock + new["groups"]["clock_network"]["total_mw"] == new["total_mw"]
    saving = old["total_mw"] - new["total_mw"]
    saving_percent = saving / old["total_mw"] * 100
    clock_saving = old["groups"]["clock_network"]["total_mw"] - new["groups"]["clock_network"]["total_mw"]
    clock_saving_percent = clock_saving / old["groups"]["clock_network"]["total_mw"] * 100

    core_us = Decimal("374.253333")
    e203_us = Decimal("386.7")
    twelve_us = e203_us * 12
    task_per_second = Decimal(150_000_000) / Decimal(696_060)
    summary = {
        "status": "KWT1_12LAYER_COMPLETE_CLOCK_POWER_AUDIT_PASS",
        "top": "dma_parallel_top",
        "primary_metric": "Complete AI Engine report_power including clock_network; full-accuracy pre-CTS net loads with high_fanout_net_threshold=0",
        "scope": "E203, task sequencer and 512 KiB shared SRAM excluded; 132 RAMSP128X16 and 8 RAMTP128X16 included",
        "checks": {
            "functional_and_saif_audit_carried_from_bit_exact_regression": True,
            "both_reports_include_clock_network": True,
            "full_accuracy_net_loads_enabled_for_both_netlists": True,
            "no_synthetic_1000pf_clock_loads": True,
            "no_negative_clock_network_group_power": True,
            "complete_equals_non_clock_plus_clock_network": True,
            "power_energy_and_throughput_recalculated": True,
        },
        "clock_net_loads_pf": {"old": old_loads, "new": new_loads},
        "power": {
            "old_complete": old,
            "new_complete": new,
            "saving_mw": saving,
            "saving_percent": saving_percent,
            "clock_network_saving_mw": clock_saving,
            "clock_network_saving_percent": clock_saving_percent,
            "old_report": "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_complete_clock/reports/power_complete_groups_saif.rpt",
            "new_report": "results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_complete_clock/reports/power_complete_groups_saif.rpt",
        },
        "energy": {
            "core_microseconds": core_us,
            "e203_microseconds": e203_us,
            "twelve_layer_microseconds": twelve_us,
            "old_core_uj": old["total_mw"] * core_us / 1000,
            "new_core_uj": new["total_mw"] * core_us / 1000,
            "old_e203_uj": old["total_mw"] * e203_us / 1000,
            "new_e203_uj": new["total_mw"] * e203_us / 1000,
            "old_twelve_layer_uj": old["total_mw"] * twelve_us / 1000,
            "new_twelve_layer_uj": new["total_mw"] * twelve_us / 1000,
            "twelve_layer_saving_uj": saving * twelve_us / 1000,
        },
        "performance": {
            "clock_mhz": 150,
            "single_layer_e203_cycles": 58_005,
            "twelve_layer_e203_cycles": 696_060,
            "task_per_second": task_per_second,
            "area_mm2": Decimal(previous["area"]["new_um2"]) / Decimal(1_000_000),
        },
        "limitations": [
            "Pre-CTS full-accuracy wire-load/pin-capacitance estimate, not a post-CTS clock-tree signoff result",
            "Twelve-layer real SAIF direct annotation plus DC propagation/default activity; not full-node measurement",
            "E203, task sequencer and 512 KiB shared SRAM deliberately excluded by owner requirement",
        ],
    }
    output = NEW / "verification_summary.json"
    output.write_text(json.dumps(strings(summary), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(strings({
        "status": summary["status"],
        "old_mw": old["total_mw"], "new_mw": new["total_mw"],
        "saving_mw": saving, "saving_percent": saving_percent,
        "new_single_layer_uj": summary["energy"]["new_e203_uj"],
        "new_twelve_layer_uj": summary["energy"]["new_twelve_layer_uj"],
        "task_per_second": task_per_second,
        "output": str(output.relative_to(ROOT)),
    }), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
