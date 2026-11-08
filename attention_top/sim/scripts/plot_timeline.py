import json
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib import font_manager

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results"
with (RESULTS / "attention_results.json").open("r", encoding="utf-8") as stream:
    report = json.load(stream)

phases = report["phases"]
core_start = phases[0]["start"]
core_cycles = report["summary"]["core_cycles"]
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
fig, ax = plt.subplots(figsize=(18, 7.2), dpi=180)
rows = {"mxe": 4, "quant": 3, "writeback": 2, "softmax_model": 1,
        "weight_fill": 0, "activation_fill": 0}
colors = {"mxe": "#4472C4", "quant": "#ED7D31", "writeback": "#70AD47",
          "softmax_model": "#A5A5A5", "weight_fill": "#5B9BD5",
          "activation_fill": "#5B9BD5"}
labels = {
    "Q_mxe": "Q", "K_mxe": "K", "V_mxe": "V", "QKt_mxe": "QK^T",
    "PV_lo_mxe": "PV_lo", "PV_hi_mxe": "PV_hi",
    "Q_quant_to_bank": "Q→AB1", "K_quant_to_bank": "K→WB1",
    "V_quant_to_bank": "V→WB0", "P_lo_quant_to_bank": "P_lo→AB0",
    "P_hi_quant_to_bank": "P_hi→AB1",
    "Q_streaming_writeback": "Q FP32", "K_streaming_writeback": "K FP32",
    "V_streaming_writeback": "V FP32", "P_streaming_writeback": "P FP32",
    "O_lo_streaming_writeback": "O_lo FP32", "O_hi_streaming_writeback": "O_hi FP32",
    "Wk_to_WB1": "Wk", "Wv_to_WB0": "Wv",
}

for event in report["intervals"]:
    if event["kind"] not in rows or event["end"] < core_start:
        continue
    start = max(core_start, event["start"]) - core_start
    end = min(core_end, event["end"]) - core_start
    duration = end - start
    if duration <= 0:
        continue
    y = rows[event["kind"]]
    ax.broken_barh([(start, duration)], (y - 0.30, 0.60),
                   facecolors=colors[event["kind"]], edgecolors="white", linewidth=0.8)
    label = labels.get(event["name"], "")
    if label and duration >= 180:
        ax.text(start + duration / 2, y, f"{label}\n{duration}", ha="center", va="center",
                fontsize=8, color="white", fontweight="bold")

for phase in phases[1:]:
    x = phase["start"] - core_start
    ax.axvline(x, color="#7F7F7F", linewidth=0.7, linestyle="--", alpha=0.65)

ax.set_xlim(0, core_cycles)
ax.set_ylim(-0.65, 4.65)
ax.set_yticks([4, 3, 2, 1, 0])
ax.set_yticklabels(["MXE", "量化器→Bank", "Generic DMA 写回", "Softmax 模型", "离线权重预取"],
                   fontsize=11, fontweight="bold")
ax.set_xlabel("核心时间（cycles，不含 SRAM 预装和初始 X/Wq Buffer 填充）", fontsize=11)
ax.set_title("单层 Attention：离线 MXFP8 输入与直接量化入 Bank 的并行时间流程",
             fontsize=15, fontweight="bold", pad=44)
ax.grid(axis="x", color="#D9D9D9", linewidth=0.6, alpha=0.7)
ax.set_axisbelow(True)
for spine in ["top", "right", "left"]:
    ax.spines[spine].set_visible(False)
ax.spines["bottom"].set_color("#7F7F7F")
ax.tick_params(axis="y", length=0)
seconds_axis = ax.secondary_xaxis("top", functions=(lambda cycles: cycles / 150.0,
                                                    lambda microseconds: microseconds * 150.0))
seconds_axis.set_xlabel("核心时间（μs @ 150 MHz）", fontsize=11)
ax.text(0, -0.53,
        f"核心 {core_cycles} cycles；MXE 发射 {report['summary']['mxe_issue_cycles']} cycles，"
        f"占比 {100 * report['summary']['mxe_issue_utilization']:.2f}%。Softmax 为 32 cycles/四行行组的周期模型，非 RTL 实测。",
        fontsize=9.5, color="#666666", ha="left")
fig.tight_layout()
for suffix in ("png", "svg"):
    fig.savefig(RESULTS / f"quantizer_mxe_timeline.{suffix}", bbox_inches="tight")
plt.close(fig)
