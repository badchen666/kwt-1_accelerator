# coding=utf-8
"""Plot a measured single-layer Attention dataflow timeline."""
import argparse
import json
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib import font_manager

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results"
parser = argparse.ArgumentParser()
parser.add_argument("--input", default="results/attention_results.json")
parser.add_argument("--output", default="results/attention_dataflow_timeline")
args = parser.parse_args()
with (ROOT / args.input).open("r", encoding="utf-8") as stream:
    report = json.load(stream)
OUTPUT = ROOT / args.output
OUTPUT.parent.mkdir(parents=True, exist_ok=True)

phases = report["phases"]
core_start = phases[0]["start"]
summary = report["summary"]
core_cycles = summary["core_cycles"]
core_end = core_start + core_cycles


def choose_cjk_font():
    preferred = [
        "Microsoft YaHei", "SimHei", "Noto Sans CJK SC",
        "Source Han Sans SC", "WenQuanYi Micro Hei", "Arial Unicode MS",
    ]
    installed = {font.name for font in font_manager.fontManager.ttflist}
    return next((name for name in preferred if name in installed), "DejaVu Sans")


plt.rcParams["font.family"] = choose_cjk_font()
plt.rcParams["axes.unicode_minus"] = False
fig, ax = plt.subplots(figsize=(19, 12.5), dpi=180)

rows = {
    "mxe": 10.0,
    "softmax_rtl": 9.0,
    "quant": 8.0,
    "writeback": 7.0,
    "weight_fill": 6.0,
    "activation_fill": 6.0,
}
buffer_rows = {"WB0": 5.0, "WB1": 4.0, "AB0": 3.0, "AB1": 2.0}
colors = {
    "mxe": "#4472C4",
    "softmax_rtl": "#8064A2",
    "quant": "#ED7D31",
    "writeback": "#70AD47",
    "weight_fill": "#5B9BD5",
    "activation_fill": "#5B9BD5",
    "buffer_read": "#4472C4",
    "buffer_write": "#ED7D31",
}
labels = {
    "Q_mxe": "Q", "K_mxe": "K", "V_mxe": "V", "QKt_mxe": "QK^T",
    "PV_lo_mxe": "PV_lo", "PV_hi_mxe": "PV_hi",
    "Q_quant_to_bank": "Q → AB1", "K_quant_to_bank": "K → WB1",
    "V_quant_to_bank": "V → WB0",
    "Q_streaming_writeback": "Q FP32", "K_streaming_writeback": "K FP32",
    "V_streaming_writeback": "V FP32",
    "O_lo_streaming_writeback": "O_lo FP32", "O_hi_streaming_writeback": "O_hi FP32",
    "Wk_to_WB1": "Wk → WB1", "Wv_to_WB0": "Wv → WB0",
}

# Each entry shows which reusable buffer supplies or receives the named operand
# during the corresponding measured producer/consumer interval.
buffer_accesses = {
    "Q_mxe": [("WB0", "read", "Wq"), ("AB0", "read", "X")],
    "K_mxe": [("WB1", "read", "Wk"), ("AB0", "read", "X")],
    "V_mxe": [("WB0", "read", "Wv"), ("AB0", "read", "X")],
    "QKt_mxe": [("WB1", "read", "K"), ("AB1", "read", "Q")],
    "PV_lo_mxe": [("WB0", "read", "V"), ("AB0", "read", "P_lo")],
    "PV_hi_mxe": [("WB0", "read", "V"), ("AB0", "read", "P_hi")],
    "Wk_to_WB1": [("WB1", "write", "Wk")],
    "Wv_to_WB0": [("WB0", "write", "Wv")],
    "Q_quant_to_bank": [("AB1", "write", "Q")],
    "K_quant_to_bank": [("WB1", "write", "K")],
    "V_quant_to_bank": [("WB0", "write", "V")],
}


def draw_buffer_access(bank, access, start, duration, operand, compact=False):
    # Upper half of a buffer lane is write; lower half is read.
    y = buffer_rows[bank] + (0.17 if access == "write" else -0.17)
    color = colors[f"buffer_{access}"]
    ax.broken_barh([(start, duration)], (y - 0.12, 0.24),
                   facecolors=color, edgecolors="white",
                   linewidth=0.35 if compact else 0.7,
                   alpha=0.90 if compact else 0.96)
    if not compact and duration >= 180:
        direction = "写" if access == "write" else "读"
        ax.text(start + duration / 2, y, f"{direction} {operand}\n{duration} cycles",
                ha="center", va="center", fontsize=7.2,
                color="white", fontweight="bold")


softmax_events = []
for event in report["intervals"]:
    kind = event["kind"]
    if kind not in rows or event["end"] < core_start:
        continue
    start = max(core_start, event["start"]) - core_start
    end = min(core_end, event["end"]) - core_start
    duration = end - start
    if duration <= 0:
        continue
    for bank, access, operand in buffer_accesses.get(event["name"], []):
        draw_buffer_access(bank, access, start, duration, operand)
    if kind == "softmax_rtl":
        group = int(event["name"].replace("Softmax_rg", ""))
        softmax_events.append((group, start, end))
        draw_buffer_access("AB0", "write", start, duration, f"P_rg{group}", compact=True)
        # Five thin lanes expose overlapping groups. A group reuses the same
        # display lane only after 5x50=250 cycles, longer than its 233-cycle window.
        y = rows[kind] - 0.32 + (group % 5) * 0.16
        ax.broken_barh([(start, duration)], (y - 0.065, 0.13),
                       facecolors=colors[kind], edgecolors="white", linewidth=0.45,
                       alpha=0.94)
        ax.text(start + duration / 2, y, f"rg{group}", ha="center", va="center",
                fontsize=5.7, color="white", fontweight="bold")
        continue

    y = rows[kind]
    ax.broken_barh([(start, duration)], (y - 0.30, 0.60),
                   facecolors=colors[kind], edgecolors="white", linewidth=0.8)
    label = labels.get(event["name"], "")
    if label and duration >= 180:
        ax.text(start + duration / 2, y, f"{label}\n{duration} cycles",
                ha="center", va="center", fontsize=8, color="white", fontweight="bold")

# Phase boundaries and descriptive phase names.
phase_titles = [
    "Q｜Wk 预取",
    "K｜Q 量化｜Wv 预取",
    "V｜K 量化",
    "QK^T｜Softmax RTL｜V 量化",
    "PV_lo｜P_hi 已就绪",
    "PV_hi",
]
for index, phase in enumerate(phases):
    start = phase["start"] - core_start
    if index > 0:
        ax.axvline(start, color="#7F7F7F", linewidth=0.75,
                   linestyle="--", alpha=0.65, zorder=0)
    ax.text(start + phase["cycles"] / 2, 10.52, phase_titles[index],
            ha="center", va="center", fontsize=9, color="#595959", fontweight="bold")

# Measured readiness and QK completion markers. Coordinates and labels come
# from the selected report so optimized configurations do not reuse stale S4 values.
softmax = report["softmax_rtl"]
p_lo_x = softmax["p_lo_ready_cycle"] - core_start
qk_end_x = softmax["qk_end_cycle"] - core_start
p_hi_x = softmax["p_hi_ready_cycle"] - core_start
markers = [
    (p_lo_x, f"P_lo 就绪\n{softmax['p_lo_ready_cycle']}", "#C00000",
     max(80, p_lo_x - 80), 8.53, "center", 8.68),
    (qk_end_x, f"QK^T 结束\n{softmax['qk_end_cycle']}", "#4472C4",
     min(core_cycles - 100, qk_end_x + 80), 9.82, "left", 9.36),
    (p_hi_x, f"P_hi 就绪\n{softmax['p_hi_ready_cycle']}", "#C00000",
     min(core_cycles - 100, p_hi_x + 80), 9.43, "left", 9.36),
]
for x, text, color, text_x, text_y, align, target_y in markers:
    ax.axvline(x, color=color, linewidth=1.1, linestyle=":", alpha=0.9, zorder=1)
    ax.annotate(text, xy=(x, target_y), xytext=(text_x, text_y),
                ha=align, va="center", fontsize=8, color=color, fontweight="bold",
                arrowprops={"arrowstyle": "-", "color": color, "linewidth": 0.8})

# P is produced directly into AB0; deliberately no P bar in the DMA/quantizer rows.
qk_start_x = next(event["start"] for event in report["intervals"]
                  if event["name"] == "QKt_mxe") - core_start
ax.text(min(core_cycles - 1200, p_hi_x + 100), 8.52,
        "P 不经过通用量化器，100 Entry 直写 AB0",
        ha="left", va="center", fontsize=8.5, color="#8064A2", fontweight="bold")
ax.text(qk_start_x + 8, 7.52, "QK／P 不写共享 SRAM（P 流量 = 0 B）",
        ha="left", va="center", fontsize=8.5, color="#548235", fontweight="bold")
ax.text(min(core_cycles - 1200, p_hi_x + 80), 3.17,
        "P：25 行组／100 Entry", ha="left", va="center",
        fontsize=8, color="#C55A11", fontweight="bold")

ax.set_xlim(0, core_cycles)
ax.set_ylim(1.55, 10.72)
ax.set_yticks([10, 9, 8, 7, 6, 5, 4, 3, 2])
ax.set_yticklabels([
    "MXE",
    "Softmax RTL＋P 直写\n（行组展开）",
    "通用量化器 → 复用 Bank",
    "Generic DMA FP32 写回",
    "离线权重预取",
    "Weight Buffer WB0",
    "Weight Buffer WB1",
    "Activation Buffer AB0",
    "Activation Buffer AB1",
], fontsize=9.6, fontweight="bold")
ax.set_xticks(range(0, core_cycles + 1, 500))
ax.set_xlabel("核心时间（cycles，不含 SRAM 预装和初始 X／Wq Buffer 填充）", fontsize=11)
ax.set_title("单层 Attention：MXE／Softmax／量化器／DMA／复用 Buffer 并行数据流",
             fontsize=16, fontweight="bold", pad=52)
ax.grid(axis="x", color="#D9D9D9", linewidth=0.6, alpha=0.7)
ax.set_axisbelow(True)
for spine in ["top", "right", "left"]:
    ax.spines[spine].set_visible(False)
ax.spines["bottom"].set_color("#7F7F7F")
ax.tick_params(axis="y", length=0)
seconds_axis = ax.secondary_xaxis(
    "top", functions=(lambda cycles: cycles / 150.0,
                      lambda microseconds: microseconds * 150.0))
seconds_axis.set_xlabel("核心时间（μs @ 150 MHz）", fontsize=11)

fig.text(0.075, 0.055,
         f"核心 {core_cycles} cycles（{summary['core_time_us_at_150MHz']:.4f} μs）；"
         f"MXE 发射 {summary['mxe_issue_cycles']} cycles，占比 "
         f"{100 * summary['mxe_issue_utilization']:.2f}%；Softmax Group II＝"
         f"{summary['softmax_max_group_ii']}，QK credit stall＝{summary['softmax_qk_credit_stalls']}。",
         fontsize=9.3, color="#595959", ha="left", va="center")
fig.text(0.075, 0.030,
         "注：Softmax 的 5 条细泳道仅用于展开相互重叠的 25 个行组，不代表 5 份硬件；"
         "Buffer 泳道上半橙色为写、下半蓝色为读，色块表示生产／消费活动窗口，并非逐拍端口占用位图。",
         fontsize=8.7, color="#7F7F7F", ha="left", va="center")

fig.tight_layout(rect=(0, 0.10, 1, 1))
for suffix in ("png", "svg"):
    fig.savefig(OUTPUT.with_suffix(f".{suffix}"), bbox_inches="tight")
plt.close(fig)
print(f"timeline: {OUTPUT.with_suffix('.png')}")
print(f"timeline: {OUTPUT.with_suffix('.svg')}")
