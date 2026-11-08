# coding=utf-8
"""Plot the RTL-measured N6 Attention→AWc→Q8.8 residual→LN1 timeline.

All event timestamps come from results/encoder_n6/timeline.json. The upper
panel shows the complete measured flow; the lower panel expands the 894-cycle
N6 window. Wide DMA/buffer bars are activity envelopes, not per-cycle grants.
"""
import json
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib import font_manager
from matplotlib.patches import Patch

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results" / "encoder_n6"
with (RESULTS / "timeline.json").open("r", encoding="utf-8") as stream:
    trace = json.load(stream)
with (RESULTS / "summary.json").open("r", encoding="utf-8") as stream:
    summary = json.load(stream)
OUTPUT = ROOT / "results" / "attention_awc_q88_ln1_timeline_opt2"


def choose_cjk_font():
    preferred = ["Microsoft YaHei", "SimHei", "Noto Sans CJK SC",
                 "Source Han Sans SC", "WenQuanYi Micro Hei", "Arial Unicode MS"]
    installed = {font.name for font in font_manager.fontManager.ttflist}
    return next((name for name in preferred if name in installed), "DejaVu Sans")


plt.rcParams["font.family"] = choose_cjk_font()
plt.rcParams["axes.unicode_minus"] = False

core_start = next(event["start"] for event in trace["intervals"]
                  if event["name"] == "Q_streaming_writeback")
n6_zero = trace["n6_start"]
wc_start = trace["wc_start"] - core_start
wc_end = trace["wc_end"] - core_start
n6_done = trace["n6_done"] - core_start
attention_end = next(event["end"] for event in trace["intervals"]
                     if event["name"] == "O_hi_streaming_writeback") - core_start
a_lo_event = next(event for event in trace["intervals"] if event["name"] == "A_lo_quant_to_bank")
a_hi_event = next(event for event in trace["intervals"] if event["name"] == "A_hi_quant_to_bank")
a_lo_start, a_lo_end = a_lo_event["start"] - core_start, a_lo_event["end"] - core_start
a_hi_start, a_hi_end = a_hi_event["start"] - core_start, a_hi_event["end"] - core_start
total_savings = 8947 - n6_done
opt2_savings = 8332 - n6_done

C = {
    "mxe": "#4472C4", "softmax": "#8064A2", "quant": "#ED7D31",
    "residual": "#C55A11", "ln": "#A64D79", "entry": "#BF9000",
    "dma_read": "#5B9BD5", "dma_write": "#70AD47",
    "buffer_read": "#4472C4", "buffer_write": "#ED7D31",
    "svec": "#7030A0", "envelope": "#A9D18E",
}

fig = plt.figure(figsize=(25, 18), dpi=180)
grid = fig.add_gridspec(2, 1, height_ratios=[1.65, 1.0], hspace=0.30)
ax = fig.add_subplot(grid[0])
az = fig.add_subplot(grid[1])

ROWS = {
    "mxe": 12.0, "softmax": 11.0, "quant": 10.0, "residual": 9.0,
    "ln": 8.0, "entry": 7.0, "dma": 6.0, "svec": 5.0,
    "WB0": 4.0, "WB1": 3.0, "AB0": 2.0, "AB1": 1.0,
}


def bar(axis, rows, row, start, duration, label, color, height=0.56,
        y_offset=0.0, fontsize=7.2, min_label_width=0, alpha=0.95,
        edgecolor="white", linewidth=0.55, text_color="white"):
    y = rows[row] + y_offset
    axis.broken_barh([(start, duration)], (y - height / 2, height),
                     facecolors=color, edgecolors=edgecolor,
                     linewidth=linewidth, alpha=alpha, zorder=3)
    if label and duration >= min_label_width:
        axis.text(start + duration / 2, y, label, ha="center", va="center",
                  fontsize=fontsize, color=text_color, fontweight="bold", zorder=4)


def buffer_access(bank, access, start, duration, operand, compact=False):
    offset = 0.18 if access == "write" else -0.18
    label = "" if compact else f"{'写' if access == 'write' else '读'} {operand}\n{duration} cycles"
    bar(ax, ROWS, bank, start, duration, label, C[f"buffer_{access}"],
        height=0.25, y_offset=offset, fontsize=6.5,
        min_label_width=180 if not compact else 10 ** 9)


def dma_access(access, start, duration, label, compact=False, envelope=False):
    offset = 0.18 if access == "write" else -0.18
    bar(ax, ROWS, "dma", start, duration, label,
        C["envelope"] if envelope else C[f"dma_{access}"],
        height=0.25, y_offset=offset, fontsize=6.4,
        min_label_width=180 if not compact else 10 ** 9,
        alpha=0.72 if envelope else 0.95,
        text_color="#375623" if envelope else "white")


labels = {
    "Q_mxe": "Q", "K_mxe": "K", "V_mxe": "V", "QKt_mxe": "QK^T",
    "PV_lo_mxe": "PV_lo", "PV_hi_mxe": "PV_hi", "Wc_mxe": "Wc／AWc",
    "Q_quant_to_bank": "Q → AB1", "K_quant_to_bank": "K → WB1",
    "V_quant_to_bank": "V → WB0", "A_lo_quant_to_bank": "A_lo → AB1",
    "A_hi_quant_to_bank": "A_hi → AB1",
}
buffer_accesses = {
    "Q_mxe": [("WB0", "read", "Wq"), ("AB0", "read", "X")],
    "K_mxe": [("WB1", "read", "Wk"), ("AB0", "read", "X")],
    "V_mxe": [("WB0", "read", "Wv"), ("AB0", "read", "X")],
    "QKt_mxe": [("WB1", "read", "K"), ("AB1", "read", "Q")],
    "PV_lo_mxe": [("WB0", "read", "V"), ("AB0", "read", "P_lo")],
    "PV_hi_mxe": [("WB0", "read", "V"), ("AB0", "read", "P_hi")],
    "Wc_mxe": [("WB0", "read", "Wc"), ("AB1", "read", "A")],
    "Wk_to_WB1": [("WB1", "write", "Wk")],
    "Wv_to_WB0": [("WB0", "write", "Wv")],
    "Wc_to_WB0": [("WB0", "write", "Wc")],
    "Q_quant_to_bank": [("AB1", "write", "Q")],
    "K_quant_to_bank": [("WB1", "write", "K")],
    "V_quant_to_bank": [("WB0", "write", "V")],
    "A_lo_quant_to_bank": [("AB1", "write", "A_lo")],
    "A_hi_quant_to_bank": [("AB1", "write", "A_hi")],
}

for event in trace["intervals"]:
    kind, name = event["kind"], event["name"]
    start = event["start"] - core_start
    end = event["end"] - core_start
    duration = end - start
    if end <= 0 or name.startswith("initial_"):
        continue
    for bank, access, operand in buffer_accesses.get(name, []):
        buffer_access(bank, access, start, duration, operand)
    if kind == "softmax_rtl":
        group = int(name.replace("Softmax_rg", ""))
        buffer_access("AB0", "write", start, duration, f"P_rg{group}", compact=True)
        bar(ax, ROWS, "softmax", start, duration, f"rg{group}", C["softmax"],
            height=0.13, y_offset=-0.32 + (group % 5) * 0.16,
            fontsize=5.3, min_label_width=0)
    elif kind == "mxe" and name in labels:
        bar(ax, ROWS, "mxe", start, duration,
            f"{labels[name]}\n{duration} cycles", C["mxe"], min_label_width=0)
    elif kind == "quant" and name in labels:
        bar(ax, ROWS, "quant", start, duration,
            f"{labels[name]}\n{duration} cycles", C["quant"], min_label_width=0)
        if name.startswith("A_"):
            dma_access("read", start, duration,
                       f"读 {name.split('_')[0]} FP32", compact=True)
    elif kind == "writeback":
        operand = name.split("_")[0]
        dma_access("write", start, duration,
                   f"{operand} FP32 写回\n{duration} cycles")
    elif kind == "weight_fill" and name in ("Wk_to_WB1", "Wv_to_WB0", "Wc_to_WB0"):
        operand = name.split("_")[0]
        dma_access("read", start, duration, f"{operand} MXFP8 预取\n{duration} cycles")

# Measured N6 envelopes and Entry stream.
groups = trace["groups"]
residual_start = groups[0]["residual_first"] - core_start
residual_end = groups[-1]["residual_last"] - core_start
y_start = groups[0]["y_first"] - core_start
y_end = groups[-1]["y_last"] - core_start
entry_start = groups[0]["entry_first"] - core_start
entry_end = groups[-1]["entry_last"] - core_start
bar(ax, ROWS, "residual", residual_start, residual_end - residual_start,
    "Q8.8（SHIFT=24）＋bias＋X\n800 beats", C["residual"], min_label_width=0)
bar(ax, ROWS, "ln", residual_start, y_end - residual_start,
    "四 Slot LayerNorm\n25 组在线 S／Q、rsqrt、归一化", C["ln"], min_label_width=0)
bar(ax, ROWS, "entry", entry_start, entry_end - entry_start,
    "signed MXFP8\n50 Entries → AB0", C["entry"], min_label_width=0)
bar(ax, ROWS, "svec", residual_start, y_end - residual_start,
    "复用 S Vector：LN 四 Slot 1R1W", C["svec"], min_label_width=0)
softmax_start = min(event["start"] for event in trace["intervals"]
                    if event["kind"] == "softmax_rtl") - core_start
softmax_end = max(event["end"] for event in trace["intervals"]
                  if event["kind"] == "softmax_rtl") - core_start
bar(ax, ROWS, "svec", softmax_start, softmax_end - softmax_start,
    "Softmax FIFO", C["svec"], min_label_width=0)
for group in groups:
    start = group["entry_first"] - core_start
    end = group["entry_last"] - core_start
    buffer_access("AB0", "write", start, end - start, "", compact=True)

param_start = trace["n6_start"] - core_start
param_end = trace["params_ready"] - core_start
dma_access("read", param_start, param_end - param_start, "", compact=True)
dma_access("read", wc_start, n6_done - wc_start,
           "X Q8.8：400×32 B（活动包络）", envelope=True)

# Phase boundaries use the actual N6 trace.
phase_titles = [
    (0, 844, "Q｜Wk 预取"), (844, 1363, "K｜Q 量化｜Wv 预取"),
    (2207, 1300, "V｜K 量化"), (3507, 1555, "QK^T｜Softmax｜V 量化"),
    (5062, a_lo_end - 5062, "PV_lo｜A_lo 四行组流式量化"),
    (a_lo_end, attention_end - a_lo_end, "PV_hi｜A_hi 流式量化"),
    (attention_end, param_start - attention_end, "A_hi 排空｜Wc 预取"),
    (param_start, 14, "参数"), (wc_start, n6_done - wc_start, "Wc｜Q8.8 残差｜四 Slot LN｜Entry"),
]
for index, (start, duration, title) in enumerate(phase_titles):
    if index:
        ax.axvline(start, color="#7F7F7F", linewidth=0.7,
                   linestyle="--", alpha=0.58, zorder=0)
    if duration >= 260:
        ax.text(start + duration / 2, 12.55, title, ha="center", va="center",
                fontsize=8.1, color="#595959", fontweight="bold")

ax.annotate("N6 参数预载 14 cycles\nγ／β／bias 共 384 B",
            xy=(param_start + 7, 5.82), xytext=(param_start - 720, 6.65),
            fontsize=7.5, color="#548235", fontweight="bold",
            arrowprops={"arrowstyle": "->", "color": "#548235", "linewidth": 0.9})
ax.text(wc_start + 25, 9.65,
        "Wc 808 cycles；信用 stall＝0；尾部排空 72 cycles",
        ha="left", va="center", fontsize=7.6, color="#C55A11", fontweight="bold")
ax.text(5070, 10.63,
        f"优化 2：A_lo／A_hi 按四行组流式量化；较优化 1 节省 {opt2_savings} cycles，较原 N6 节省 {total_savings} cycles",
        ha="left", va="center", fontsize=8.0, color="#9E480E", fontweight="bold")

ax.set_xlim(0, n6_done + 250)
ax.set_ylim(0.55, 12.78)
ax.set_yticks([ROWS[key] for key in ["mxe", "softmax", "quant", "residual", "ln", "entry",
                                           "dma", "svec", "WB0", "WB1", "AB0", "AB1"]])
ax.set_yticklabels([
    "MXE", "Softmax RTL＋P 直写", "通用量化器 → 复用 Bank",
    "ACC65→Q8.8→bias＋X", "LayerNorm 1", "signed MXFP8 Entry",
    "DMA／共享 SRAM\n上：写，下：读", "S Vector Buffer",
    "Weight Buffer WB0", "Weight Buffer WB1",
    "Activation Buffer AB0", "Activation Buffer AB1",
], fontsize=8.8, fontweight="bold")
ax.set_xticks(range(0, n6_done + 1, 500))
ax.set_xlabel("核心时间（cycles；不含 SRAM 预装和初始 X／Wq Buffer 填充）", fontsize=10.5)
ax.set_title("N6 优化 2 实测：PV／A 四行组流式量化 → AWc → Q8.8 残差 → 四 Slot LayerNorm",
             fontsize=16, fontweight="bold", pad=42)
ax.grid(axis="x", color="#D9D9D9", linewidth=0.55, alpha=0.65)
ax.set_axisbelow(True)
for spine in ["top", "right", "left"]:
    ax.spines[spine].set_visible(False)
ax.tick_params(axis="y", length=0)
ax.tick_params(axis="x", labelsize=8)
seconds_axis = ax.secondary_xaxis("top", functions=(lambda cycles: cycles / 150.0,
                                                    lambda microseconds: microseconds * 150.0))
seconds_axis.set_xlabel("核心时间（μs @ 150 MHz）", fontsize=10.5)

# Lower panel: exact per-group N6 timestamps, relative to n6_start.
ZROWS = {
    "mxe": 9.0, "residual": 8.0, "ln": 7.0, "entry": 6.0,
    "dma": 5.0, "svec": 4.0, "WB0": 3.0, "AB1": 2.0, "AB0": 1.0,
}
zwc_start = trace["wc_start"] - n6_zero
zwc_end = trace["wc_end"] - n6_zero
zdone = trace["n6_done"] - n6_zero
bar(az, ZROWS, "mxe", zwc_start, zwc_end - zwc_start,
    "Wc／AWc：808 cycles，800 issue（99.0099%）", C["mxe"], min_label_width=0)
for group in groups:
    rg = group["group"]
    rs = group["residual_first"] - n6_zero
    re = group["residual_last"] - n6_zero
    ys = group["y_first"] - n6_zero
    ye = group["y_last"] - n6_zero
    es = group["entry_first"] - n6_zero
    ee = group["entry_last"] - n6_zero
    bar(az, ZROWS, "residual", rs, re - rs, f"g{rg}", C["residual"],
        height=0.50, fontsize=5.4, min_label_width=0)
    # Four display lanes expose the true overlap; each lane is reused after 128 cycles.
    bar(az, ZROWS, "ln", rs, ye - rs, f"g{rg}", C["ln"],
        height=0.15, y_offset=-0.30 + (rg % 4) * 0.20,
        fontsize=5.2, min_label_width=0)
    bar(az, ZROWS, "entry", es, ee - es, f"g{rg}", C["entry"],
        height=0.48, fontsize=5.2, min_label_width=0)

bar(az, ZROWS, "dma", 0, trace["params_ready"] - n6_zero,
    "", C["dma_read"], height=0.25, y_offset=-0.18)
bar(az, ZROWS, "dma", zwc_start, zdone - zwc_start,
    "X Q8.8：12800 B／400 次 32 B 读（活动包络，非逐拍占用）",
    C["envelope"], height=0.25, y_offset=-0.18, fontsize=6.8,
    min_label_width=0, alpha=0.72, text_color="#375623")
az.text(7, 5.19, "γ／β／bias：384 B／14 cycles", ha="center", va="center",
        fontsize=6.5, color="#2F5597", fontweight="bold")
bar(az, ZROWS, "svec", groups[0]["residual_first"] - n6_zero,
    groups[-1]["y_last"] - groups[0]["residual_first"],
    "复用 128 Entry S Vector：四 Slot 逻辑分区；写 R／读 X 同拍 1R1W",
    C["svec"], min_label_width=0)
bar(az, ZROWS, "WB0", zwc_start, zwc_end - zwc_start,
    "读 Wc MXFP8", C["buffer_read"], height=0.25, y_offset=-0.18, min_label_width=0)
bar(az, ZROWS, "AB1", zwc_start, zwc_end - zwc_start,
    "读 A MXFP8", C["buffer_read"], height=0.25, y_offset=-0.18, min_label_width=0)
bar(az, ZROWS, "AB0", groups[0]["entry_first"] - n6_zero,
    groups[-1]["entry_last"] - groups[0]["entry_first"],
    "写 X1 signed MXFP8 Entry 0～49（PACK 通道，不占共享 SRAM 写口）",
    C["buffer_write"], height=0.25, y_offset=0.18, min_label_width=0)

for x, text, color in [(zwc_start, "Wc 启动", "#4472C4"),
                       (zwc_end, "Wc 完成", "#4472C4"),
                       (zdone, "LN／Entry 排空", "#A64D79")]:
    az.axvline(x, color=color, linewidth=0.9, linestyle=":", alpha=0.85)
    az.text(x + 5, 9.56, text, ha="left", va="center", fontsize=7.0,
            color=color, fontweight="bold")
az.text(32, 8.55, "R：每组 32 cycles，连续 25 组；800 beats",
        ha="left", va="center", fontsize=7.4, color="#C55A11", fontweight="bold")
az.text(95, 7.55, "LN 条带从 R 输入画到 Y 完成；四条细泳道仅展开组间交叠，不代表四套算子",
        ha="left", va="center", fontsize=7.1, color="#A64D79", fontweight="bold")
az.text(110, 6.52, "Entry 完成最大 Group II＝32 cycles；50 Entries 全对",
        ha="left", va="center", fontsize=7.2, color="#7F6000", fontweight="bold")
az.text(28, 4.55, "信用峰值 8／16；Wc 信用停顿＝0；tile drop＝0",
        ha="left", va="center", fontsize=7.1, color="#7030A0", fontweight="bold")

az.set_xlim(0, 915)
az.set_ylim(0.50, 9.82)
az.set_yticks([ZROWS[key] for key in ["mxe", "residual", "ln", "entry", "dma",
                                           "svec", "WB0", "AB1", "AB0"]])
az.set_yticklabels([
    "MXE", "ACC65→Q8.8→R\n（四行组展开）", "LayerNorm\nR 输入→Y 完成",
    "signed MXFP8 Entry", "DMA／共享 SRAM 读", "S Vector Buffer",
    "WB0", "AB1", "AB0",
], fontsize=8.5, fontweight="bold")
az.set_xticks(range(0, 901, 50))
az.set_xlabel("N6 局部时间（cycles；0＝参数预载启动）", fontsize=10.5)
az.set_title("N6 局部放大：参数预载 14 cycles＋Wc／残差／LN／Entry 880 cycles＝总计 894 cycles",
             fontsize=12.5, fontweight="bold", pad=12)
az.grid(axis="x", color="#D9D9D9", linewidth=0.55, alpha=0.70)
az.set_axisbelow(True)
for spine in ["top", "right", "left"]:
    az.spines[spine].set_visible(False)
az.tick_params(axis="y", length=0)
az.tick_params(axis="x", labelsize=7.5)
zseconds = az.secondary_xaxis("top", functions=(lambda cycles: cycles / 150.0,
                                                lambda microseconds: microseconds * 150.0))
zseconds.set_xlabel("N6 局部时间（μs @ 150 MHz）", fontsize=9.5)

legend = [
    Patch(facecolor=C["mxe"], label="RTL 实测事件／行组时间戳"),
    Patch(facecolor=C["envelope"], label="实测流量对应的活动包络（非逐拍占用）"),
]
ax.legend(handles=legend, loc="lower right", bbox_to_anchor=(1.0, 1.005),
          frameon=False, fontsize=8.5, ncol=2)

fig.text(0.055, 0.048,
         f"核心起点至 LN1 Entry 完成：{n6_done} cycles＝{n6_done / 150.0:.6f} μs，较优化 1 节省 {opt2_savings}、较原 N6 节省 {total_savings} cycles；"
         f"Attention／A_lo 前缀 {attention_end}＋A_hi 排空／Wc 预取 {param_start - attention_end}＋N6 {summary['n6_total_cycles']} cycles。"
         "该总长不包含后续 FFN 和第二次残差／LN，不是完整 Encoder 周期。",
         fontsize=9.0, color="#595959", ha="left")
fig.text(0.055, 0.024,
         "Buffer 上半橙色为写、下半蓝色为读；所有数值、周期和组间交叠来自 N6 RTL 重跑。"
         "共享 SRAM 峰值 32 B/cycle，Wc 后参数读取 0 次、非 X 地址读取 0 次、写流量 0 B。",
         fontsize=8.6, color="#7F7F7F", ha="left")
fig.tight_layout(rect=(0, 0.068, 1, 1))
OUTPUT.parent.mkdir(parents=True, exist_ok=True)
for suffix in ("png", "svg"):
    fig.savefig(OUTPUT.with_suffix(f".{suffix}"), bbox_inches="tight")
plt.close(fig)
print(f"timeline: {OUTPUT.with_suffix('.png')}")
print(f"timeline: {OUTPUT.with_suffix('.svg')}")
print(f"core_start={core_start}; attention_end={attention_end}; n6_start={param_start}; "
      f"wc={wc_start}..{wc_end}; done={n6_done}")
