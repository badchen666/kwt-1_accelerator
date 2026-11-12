#!/usr/bin/env python3
"""Verify 12x12 contest captures and generate the two-scope final PPA report."""
from common import *
import re

OUT = ROOT / "contest_ppa_20261112"
COMPONENTS = ("engine", "e203", "control", "shared_sram")
LABELS = {"engine": "AI Engine＋内部 SRAM", "e203": "E203＋ITCM／DTCM",
          "control": "任务序列器＋互连", "shared_sram": "512 KiB 共享 SRAM"}


def power(kind):
    text = (OUT / f"power_{kind}/reports/power_groups.rpt").read_text()
    match = re.search(r"^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW", text, re.M)
    assert match, kind
    groups = {}
    for item in re.finditer(r"^\s*(memory|register|combinational|clock_network|black_box|io_pad|sequential)\s+"
                            r"(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(", text, re.M):
        groups[item[1]] = dict(internal_mw=float(item[2]), switching_mw=float(item[3]),
                               leakage_uw=float(item[4]), total_mw=float(item[5]))
    annotation_text = (OUT / f"power_{kind}/reports/saif_annotation.rpt").read_text()
    annotation = {}
    for name in ("Nets", "Ports", "Pins"):
        found = re.search(rf"^\s*{name}\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)\((\d+\.\d+)%\)"
                          rf"\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)", annotation_text, re.M)
        assert found, (kind, name)
        annotation[name] = dict(user=int(found[1]), user_percent=float(found[2]),
                                default=int(found[3]), default_percent=float(found[4]),
                                propagated=int(found[5]), propagated_percent=float(found[6]),
                                total=int(found[7]))
    area_text = (OUT / f"power_{kind}/reports/area.rpt").read_text()
    area_match = re.search(r"Total cell area:\s+(\d+\.\d+)", area_text)
    assert area_match, kind
    return dict(internal_mw=float(match[1]), switching_mw=float(match[2]),
                leakage_uw=float(match[3]), total_mw=float(match[4]),
                dynamic_mw=float(match[1]) + float(match[2]),
                area_um2=float(area_match[1]), groups=groups, annotation=annotation)


def main():
    tasks = [json.loads((OUT / f"task{index:02d}.json").read_text()) for index in range(12)]
    assert all(task["status"] == "CONTEST_TASK_12LAYER_PASS" for task in tasks)
    assert all(len(task["layers"]) == 12 for task in tasks)
    for task in tasks:
        for layer in task["layers"]:
            assert layer["firmware_words"] == 379
            assert layer["boot_to_complete_cycles"] == 177901
            assert layer["saif_duration_ps"] == 177901 * 6667
            assert layer["status"] == "E203_RTL_ENCODER_2X2_PASS"
            assert layer["ln1_y_mismatches"] == 0 and layer["ln2_y_mismatches"] == 0
            assert layer["ln1_entry_data_mismatches"] == 0 and layer["ln2_entry_data_mismatches"] == 0
            assert layer["ln1_entry_scale_mismatches"] == 0 and layer["ln2_entry_scale_mismatches"] == 0
    # This proof licenses reusing the high-coverage mapped Engine activity for
    # the repeated tasks: every task has identical timing and output per layer.
    for layer in range(12):
        reference = tasks[0]["layers"][layer]
        for task in tasks[1:]:
            current = task["layers"][layer]
            assert current["output_sha256"] == reference["output_sha256"], (task["task"], layer)
            assert current["saif_duration_ps"] == reference["saif_duration_ps"]
    activity = json.loads((OUT / "activity_manifest.json").read_text())
    assert activity["status"] == "CONTEST_12TASK_SAIF_MERGE_PASS" and activity["windows"] == 144
    total_cycles = sum(task["total_cycles"] for task in tasks)
    assert total_cycles == 25_617_744 and activity["cycles"] == total_cycles
    total_seconds = total_cycles / 150e6
    duration_ps = activity["duration_ps"]
    powers = {kind: power(kind) for kind in COMPONENTS}
    engine_area = powers["engine"]["area_um2"]
    control_area = powers["control"]["area_um2"]
    area_mm2 = (engine_area + control_area) / 1e6
    scenarios = {}
    for name, included in (("with_shared_sram", COMPONENTS), ("without_shared_sram", COMPONENTS[:-1])):
        internal = sum(powers[kind]["internal_mw"] for kind in included)
        switching = sum(powers[kind]["switching_mw"] for kind in included)
        leakage_uw = sum(powers[kind]["leakage_uw"] for kind in included)
        total = internal + switching + leakage_uw / 1000.0
        scenarios[name] = dict(components=list(included), internal_mw=internal,
                               switching_mw=switching, leakage_uw=leakage_uw,
                               dynamic_mw=internal + switching, total_mw=total,
                               total_12task_energy_uj=total * duration_ps / 1e9,
                               single_task_energy_uj=total * duration_ps / 1e9 / 12)
    result = dict(status="CONTEST_12TASK_SYSTEM_PPA_PASS",
                  clock_mhz=150.0, process="SMIC40 HVT TT 1.10 V 25 C", stage="pre-CTS DC",
                  tasks=12, layers_per_task=12, valid_windows=144,
                  total_cycles=total_cycles, total_seconds_150mhz=total_seconds,
                  single_task_cycles=total_cycles // 12,
                  single_task_ms_150mhz=total_cycles / 12 / 150e3,
                  throughput_task_s=12 / total_seconds,
                  area_mm2=area_mm2, area_limit_mm2=2.25,
                  area_margin_mm2=2.25 - area_mm2,
                  area_accounting="AI Engine plus new control/interconnect; reused E203, TCM and 512 KiB shared SRAM excluded.",
                  powers=powers, scenarios=scenarios,
                  workload="Repeat the same validated twelve-layer representative workload twelve times; not twelve distinct audio samples.",
                  engine_activity="144-window RTL SAIF plus repeated matched high-coverage mapped ICG/SRAM SAIF; identical output/timing proof across tasks.",
                  sram_organization="Shared SRAM: 256 RAMTP1024X16 (4 banks, 1R1W); TCM: 16 RAMSP4096X16 total.",
                  exclusions="No post-CTS clock tree, layout parasitics, analog blocks, chip I/O or off-chip devices.")
    (OUT / "final_ppa.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    with_sram = scenarios["with_shared_sram"]
    without_sram = scenarios["without_shared_sram"]
    lines = [
        "# KWT-1 2×2 AI Engine 赛题最终 PPA 报告", "",
        "## 统一计量结果", "",
        "| 指标 | 含共享 SRAM 功耗 | 不含共享 SRAM 功耗 |",
        "|---|---:|---:|",
        "| 十二层任务吞吐（task/s） | %.6f | %.6f |" % (result["throughput_task_s"], result["throughput_task_s"]),
        "| 单任务时间（ms） | %.6f | %.6f |" % (result["single_task_ms_150mhz"], result["single_task_ms_150mhz"]),
        "| 平均功耗（mW） | %.4f | %.4f |" % (with_sram["total_mw"], without_sram["total_mw"]),
        "| 其中动态功耗（mW） | %.4f | %.4f |" % (with_sram["dynamic_mw"], without_sram["dynamic_mw"]),
        "| 其中静态功耗（mW） | %.4f | %.4f |" % (with_sram["leakage_uw"] / 1000, without_sram["leakage_uw"] / 1000),
        "| 单任务能耗（µJ） | %.4f | %.4f |" % (with_sram["single_task_energy_uj"], without_sram["single_task_energy_uj"]),
        "| 十二任务总能耗（µJ） | %.4f | %.4f |" % (with_sram["total_12task_energy_uj"], without_sram["total_12task_energy_uj"]),
        "| 赛题面积（mm²） | %.6f | %.6f |" % (area_mm2, area_mm2),
        "| 距 2.25 mm² 上限余量（mm²） | %.6f | %.6f |" % (result["area_margin_mm2"], result["area_margin_mm2"]),
        "", "## 功耗组件拆分", "",
        "| 组件 | 动态（mW） | 静态（mW） | 合计（mW） |",
        "|---|---:|---:|---:|",
    ]
    for kind in COMPONENTS:
        item = powers[kind]
        lines.append("| %s | %.4f | %.4f | %.4f |" % (LABELS[kind], item["dynamic_mw"], item["leakage_uw"] / 1000, item["total_mw"]))
    lines += [
        "", "## 计时、功能与活动率验收", "",
        "- 12 个任务 × 每任务 12 层，共 144 个不相交有效窗口全部通过；每层 177,901 cycles。",
        "- 总有效周期：%s cycles；按 150 MHz 为 %.9f s；吞吐为 %.6f task/s。" % (f"{total_cycles:,}", total_seconds, result["throughput_task_s"]),
        "- 每层从 CPU 释放运行计时到完成写回被接受，包含 host→DTCM、E203 固件 DTCM→共享 SRAM、总线等待、描述符解析、计算及完成握手；复位与测试准备排除。",
        "- LN1／LN2 数值、entry data 和 scale 在所有窗口均为零失配。该结论不是官方 8,000 条语音测试集准确率。",
        "- 各任务同一层的输出 SHA-256 和 SAIF 时长完全一致，支持重复门级高覆盖率活动。",
        "", "| 分区 | Nets 用户标注 | Pins 用户标注 | Pins 默认活动 | Pins 传播活动 |",
        "|---|---:|---:|---:|---:|",
    ]
    for kind in COMPONENTS:
        annotation = powers[kind]["annotation"]
        lines.append("| %s | %.2f%% | %.2f%% | %.2f%% | %.2f%% |" %
                     (LABELS[kind], annotation["Nets"]["user_percent"], annotation["Pins"]["user_percent"],
                      annotation["Pins"]["default_percent"], annotation["Pins"]["propagated_percent"]))
    lines += [
        "", "## 面积与建模边界", "",
        "- 赛题面积仅包括 AI Engine、内部 SRAM、新增任务序列器与互连：%.6f mm²；复用 E203、TCM 和 512 KiB 共享 SRAM 不计面积。" % area_mm2,
        "- 共享 SRAM 功耗模型：4 bank × 64 个 RAMTP1024X16，共 256 宏，保持 1R1W 与字节写使能；E203 ITCM／DTCM 合计 16 个 RAMSP4096X16。",
        "- 工艺角为 SMIC40 HVT TT／1.10 V／25 ℃，150 MHz，pre-CTS DC；不包含后端时钟树、布局寄生、模拟模块、芯片 I/O 与片外设备。",
        "- 十二次任务重复同一套已验证十二层代表工作负载，不冒充十二个不同语音样本。",
        "- 平均功耗使用统一 144 窗口活动；能耗按整数 ps SAIF 时长计算，吞吐按赛题 150 MHz 周期数计算，两者仅有 6.667 ns 与精确 1/150 MHz 的微小量化差异。",
    ]
    (OUT / "final_ppa.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in result.items() if key not in ("powers",)}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
