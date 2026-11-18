#!/usr/bin/env python3
"""Plot measured Encoder scheduling, labelled ping-pong traffic and SRAM bandwidth."""
import csv
import json
import os
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.patches import Patch

ROOT = Path(__file__).resolve().parents[1]
RESULT = Path(os.environ.get(
    "FULL_RESULT_DIR", str(ROOT / "sim" / "results" / "e203_sysbus32_swimlane" / "layer00")))
TIMELINE = RESULT / "timeline.json"
TRAFFIC = RESULT / "traffic.csv"
TRAFFIC_SUMMARY = RESULT / "traffic_summary.json"
OUTPUT = Path(os.environ.get(
    "FULL_OUTPUT", str(ROOT / "docs" / "images" / "encoder_e203_sysbus32_swimlane_2x2.png")))
TITLE = os.environ.get(
    "FULL_TITLE", "KWT-1 2 MXE × 2 lane 真实 E203＋32 bit SysBus 完整单层 Encoder 实测泳道图")
TIMING_NOTE = os.environ.get(
    "FULL_TIMING_NOTE", "算子、AB／WB 与 SysBus 均来自最终 RTL 逐周期采样；外部共享 SRAM 访问上限为 4 B/cycle")

plt.rcParams["font.sans-serif"] = ["Microsoft YaHei", "SimHei", "Noto Sans CJK SC", "DejaVu Sans"]
plt.rcParams["axes.unicode_minus"] = False

COLORS = {
    "mxe": "#3B82F6",
    "softmax": "#8B5CF6",
    "ln": "#14B8A6",
    "quant": "#F59E0B",
    "gelu": "#EC4899",
    "writeback": "#64748B",
    "weight": "#10B981",
    "host": "#78716C",
    "buffer_read": "#2563EB",
    "buffer_write": "#F97316",
    "conflict": "#DC2626",
    "sram_write": "#7C3AED",
    "sram_write_total": "#5B21B6",
}
LANES = [
    ("stage", "完整阶段"),
    ("mxe", "MXE 矩阵运算"),
    ("softmax", "Softmax RTL"),
    ("ln", "残差＋LayerNorm"),
    ("quant", "通用量化器"),
    ("gelu", "FFN1 bias＋GELU＋量化 RTL"),
    ("writeback", "其他 FP32 写回"),
    ("weight", "共享 SRAM 读数据／源区 DMA"),
    ("ab0", "AB0 激活 Ping-pong"),
    ("ab1", "AB1 激活 Ping-pong"),
    ("wb0", "WB0 权重 Ping-pong"),
    ("wb1", "WB1 权重 Ping-pong"),
]
Y = {name: len(LANES) - 1 - index for index, (name, _) in enumerate(LANES)}
BUFFER_BANKS = (("ab", 0, "ab0"), ("ab", 1, "ab1"),
                ("wb", 0, "wb0"), ("wb", 1, "wb1"))
QUANT_READ_LABELS = {
    "Q": "Q", "K": "K", "V": "V", "A_lo": "PV_lo", "A_hi": "PV_hi",
}
NO_READ_ADDR = 0xFFFFFFFF


def read_operands(base_name):
    """Return the AB/WB operand labels for one measured 2×2 GEMM event."""
    fixed = {
        "Q": ("X", "Wq"), "K": ("X", "Wk"), "V": ("X", "Wv"),
        "QK_lo": ("Q", "K"), "QK_hi": ("Q", "K"),
        "PV_lo": ("P_lo", "V"), "PV_hi": ("P_hi", "V"),
        "Wc_lo": ("A", "Wc"), "Wc_hi": ("A", "Wc"),
    }
    if base_name in fixed:
        return fixed[base_name]
    if base_name.startswith("FFN1_"):
        return "X1", "W1"
    if base_name.startswith("FFN2_r"):
        row_tag = base_name.split("_")[1]
        return f"G_{row_tag}", "W2"
    return None


def fill_read_label(event_name, address):
    """Identify a fill source even when activation and weight DMA overlap."""
    regions = (
        ("initial_X", 0x09000, 0x0F400, "X"),
        ("initial_Wq", 0x10000, 0x14000, "Wq"),
        ("Wk", 0x14000, 0x18000, "Wk"),
        ("Wv", 0x18000, 0x1C000, "Wv"),
        ("Wc", 0x1C000, 0x20000, "Wc"),
        ("X1_LN_SRAM", 0x20000, 0x2C800, "X1（LN Entry）"),
        ("G_", 0x38000, 0x51000, "G"),
        ("W2_", 0x51000, 0x61000, "W2"),
        ("W1_", 0x6C000, 0x7C000, "W1"),
    )
    for prefix, start, end, label in regions:
        if event_name.startswith(prefix) and start <= address < end:
            if prefix == "G_":
                label = event_name.split("_SRAM", 1)[0]
            elif prefix in ("W1_", "W2_"):
                label = event_name.split("_to_", 1)[0]
            return f"fill:{event_name}", label
    raise ValueError(f"fill source/address mismatch: {event_name}, addr=0x{address:X}")


def classify_sram_read(cycle, address, data):
    """Attribute every accepted read using the active measured job and its source range."""
    if 0x1000 <= address < 0x1000 + 133 * 128:
        return "control", "DMA 描述符", True
    active = [event for event in data["intervals"]
              if event["start"] <= cycle < event["end"]]
    fills = [event for event in active
             if event["kind"] in ("weight_fill", "activation_fill")]
    candidates = []
    for event in fills:
        try:
            candidates.append(fill_read_label(event["name"], address))
        except ValueError:
            pass
    if len(candidates) == 1:
        key, label = candidates[0]
        return key, label, False
    if len(candidates) > 1:
        raise ValueError(f"ambiguous fill source at cycle={cycle}, addr=0x{address:X}")

    quants = [event for event in active if event["kind"] == "quant"]
    if len(quants) == 1:
        base_name = quants[0]["name"].removesuffix("_quant_to_bank")
        return f"quant:{base_name}", QUANT_READ_LABELS[base_name], False

    gelus = [event for event in active if event["kind"] == "gelu_rtl"]
    if gelus:
        if 0x7C000 <= address < 0x7D400:
            return "b1", "b1（Q8.8）", False
        if 0x20000 <= address < 0x2C800:
            return "FFN1_Q88_spill", "FFN1 Q8.8 spill", False
        raise ValueError(f"unknown FFN1 source at cycle={cycle}, addr=0x{address:X}")

    windows = [window for window in data["ln_windows"]
               if window["start"] <= cycle < window["end"]]
    if windows:
        if "LN1" in windows[0]["name"]:
            return "LN1", "γ1β1/bc＋X", False
        return "LN2", "γ2β2/b2＋X1", False
    raise ValueError(f"unmapped shared-SRAM read at cycle={cycle}, addr=0x{address:X}")


def collect_sram_read_annotations(rows, data, core_start):
    groups = {}
    for row in rows:
        size = row["sram_read_bytes"]
        if not size:
            continue
        cycle = row["cycle"]
        key, label, control = classify_sram_read(
            cycle, row["sram_read_addr"], data)
        group = groups.setdefault(key, {"key": key, "label": label, "control": control,
                                        "cycles": [], "read_bytes": 0})
        if group["control"] != control:
            raise ValueError(f"inconsistent SRAM annotation class: {key}")
        group["cycles"].append(cycle)
        group["read_bytes"] += size

    items = []
    for group in groups.values():
        cycles = group["cycles"]
        runs = []
        run_start = previous = cycles[0]
        for cycle in cycles[1:] + [None]:
            if cycle is None or cycle != previous + 1:
                runs.append((run_start - core_start, previous + 1 - core_start))
                run_start = cycle
            previous = cycle
        items.append({**group, "events": len(cycles),
                      "start": min(cycles) - core_start, "end": max(cycles) + 1 - core_start,
                      "runs": runs})

    # Greedy non-overlap colouring keeps all concurrent readers inside this one lane.
    tracks = []
    for item in sorted((item for item in items if not item["control"]),
                       key=lambda value: (value["start"], value["end"])):
        for track, last_end in enumerate(tracks):
            if item["start"] >= last_end:
                tracks[track] = item["end"]
                item["track"] = track
                break
        else:
            item["track"] = len(tracks)
            tracks.append(item["end"])
    return items, len(tracks)


def short_name(name):
    replacements = {
        "_mxe": "", "_quant_to_bank": "", "_streaming_writeback": "",
        "_to_WB0": "→WB0", "_to_WB1": "→WB1",
        "FFN1_GELU_": "FFN1+GELU ", "Softmax_rg": "rg",
    }
    result = name
    for old, new in replacements.items():
        result = result.replace(old, new)
    return result


def lane_for(event):
    name, kind = event["name"], event["kind"]
    if kind == "mxe":
        return "mxe", COLORS["mxe"]
    if kind == "softmax_rtl":
        return "softmax", COLORS["softmax"]
    if kind == "quant":
        return "quant", COLORS["quant"]
    if kind == "gelu_rtl":
        return "gelu", COLORS["gelu"]
    if kind in ("weight_fill", "activation_fill"):
        return "weight", COLORS["weight"]
    if kind == "host_preload":
        return "weight", COLORS["host"]
    if kind == "writeback":
        if name.startswith("FFN1_GELU_"):
            return "gelu", COLORS["gelu"]
        return "writeback", COLORS["writeback"]
    raise ValueError(f"unknown interval kind: {event}")


def load_traffic(core_start, core_end):
    with TRAFFIC.open(newline="", encoding="utf-8") as stream:
        rows = [{key: int(value) for key, value in row.items()}
                for row in csv.DictReader(stream)]
    cycles = [row["cycle"] for row in rows]
    if cycles != list(range(len(rows))):
        raise ValueError("traffic.csv cycles are not contiguous from zero")
    core = [row for row in rows if core_start <= row["cycle"] < core_end]
    if len(core) != core_end - core_start:
        raise ValueError("traffic.csv does not cover the complete core window")
    for row in core:
        read_size = row["sram_read_bytes"]
        read_addr = row["sram_read_addr"]
        if read_size not in (0, 4) or ((read_size == 0) != (read_addr == NO_READ_ADDR)):
            raise ValueError(f"invalid 32-bit SysBus read sample: {row}")
        if row["sram_write_bytes"] not in (0, 4) or row["sram_init_write_bytes"] not in (0, 4):
            raise ValueError(f"invalid 32-bit SysBus write sample: {row}")
        # dbg_mem_wr is the unified write port and already includes init writes.
        if row["sram_init_write_bytes"] > row["sram_write_bytes"]:
            raise ValueError(f"init write is not included in unified write sample: {row}")
        for prefix in ("ab", "wb"):
            for operation in ("read", "write"):
                bank = row[f"{prefix}_{operation}_bank"]
                size = row[f"{prefix}_{operation}_bytes"]
                if bank not in (-1, 0, 1) or size not in (0, 66) or ((bank >= 0) != (size == 66)):
                    raise ValueError(f"invalid {prefix} {operation} sample: {row}")
    return core


def event_runs(rows, core_start, predicate):
    cycles = [row["cycle"] for row in rows if predicate(row)]
    if not cycles:
        return []
    runs = []
    start = previous = cycles[0]
    for cycle in cycles[1:]:
        if cycle != previous + 1:
            runs.append((start - core_start, previous + 1 - core_start))
            start = cycle
        previous = cycle
    runs.append((start - core_start, previous + 1 - core_start))
    return runs


def series(rows, core_start, core_end, field):
    values = [0] * (core_end - core_start)
    for row in rows:
        values[row["cycle"] - core_start] = row[field]
    return values


def summarize_traffic(rows, core_start, core_end, output=TRAFFIC_SUMMARY):
    summary = {
        "status": "PASS", "core_start_cycle": core_start, "core_end_cycle": core_end,
        "core_cycles": core_end - core_start, "buffer_entry_bytes": 66,
        "buffers": {}, "shared_sram": {},
    }
    total_conflicts = 0
    for prefix, bank, base in BUFFER_BANKS:
        read_rows = [row for row in rows if row[f"{prefix}_read_bank"] == bank]
        write_rows = [row for row in rows if row[f"{prefix}_write_bank"] == bank]
        conflicts = [row["cycle"] for row in rows
                     if row[f"{prefix}_read_bank"] == bank and row[f"{prefix}_write_bank"] == bank]
        total_conflicts += len(conflicts)
        summary["buffers"][base.upper()] = {
            "read_entries": len(read_rows), "write_entries": len(write_rows),
            "read_bytes": sum(row[f"{prefix}_read_bytes"] for row in read_rows),
            "write_bytes": sum(row[f"{prefix}_write_bytes"] for row in write_rows),
            "same_bank_read_write_conflicts": len(conflicts),
            "first_conflict_cycles": conflicts[:16],
        }
    total_write = series(rows, core_start, core_end, "sram_write_bytes")
    init_write = series(rows, core_start, core_end, "sram_init_write_bytes")
    normal_write = [total - init for total, init in zip(total_write, init_write)]
    read = series(rows, core_start, core_end, "sram_read_bytes")
    summary["shared_sram"] = {
        "read_bytes": sum(read), "normal_write_bytes": sum(normal_write),
        "init_write_bytes": sum(init_write), "total_write_bytes": sum(total_write),
        "peak_read_bytes_per_cycle": max(read),
        "peak_normal_write_bytes_per_cycle": max(normal_write),
        "peak_init_write_bytes_per_cycle": max(init_write),
        "peak_total_write_bytes_per_cycle": max(total_write),
        "observed_read_bytes_per_cycle": sorted(set(read)),
        "observed_total_write_bytes_per_cycle": sorted(set(total_write)),
    }
    if total_conflicts:
        summary["status"] = "FAIL_SAME_BANK_READ_WRITE"
    output.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return summary


def operand_activity(rows, core_start, start, end, prefix, operation, bank):
    cycles = [row["cycle"] for row in rows
              if start <= row["cycle"] < end and row[f"{prefix}_{operation}_bank"] == bank]
    if not cycles:
        return None
    best_start = best_end = run_start = previous = cycles[0]
    activity_runs = []
    for cycle in cycles[1:] + [None]:
        if cycle is None or cycle != previous + 1:
            activity_runs.append((run_start - core_start, previous + 1 - core_start))
            if previous + 1 - run_start > best_end - best_start:
                best_start, best_end = run_start, previous + 1
            run_start = cycle
        previous = cycle
    return {
        "start": min(cycles) - core_start, "end": max(cycles) + 1 - core_start,
        "solid_start": best_start - core_start, "solid_end": best_end - core_start,
        "runs": activity_runs,
    }


def add_annotation(annotations, lane, activity, text, operation):
    if activity is not None and text:
        annotations[lane].append({**activity, "text": text, "operation": operation})


def collect_buffer_annotations(rows, data, core_start):
    annotations = {base: [] for _, _, base in BUFFER_BANKS}
    for event in data["intervals"]:
        name, kind = event["name"], event["kind"]
        start, end = event["start"], event["end"]
        if end <= core_start:
            continue
        if kind == "mxe":
            base_name = name.removesuffix("_mxe")
            operands = read_operands(base_name)
            if operands is None:
                raise ValueError(f"unknown 2×2 GEMM operands: {base_name}")
            ab_label, wb_label = operands
            for prefix, bank, base in BUFFER_BANKS:
                label = ab_label if prefix == "ab" else wb_label
                activity = operand_activity(rows, core_start, start, end, prefix, "read", bank)
                add_annotation(annotations, base, activity, label, "read")
        elif kind == "weight_fill":
            label = name.split("_to_", 1)[0].replace("initial_", "")
            for bank in (0, 1):
                activity = operand_activity(rows, core_start, start, end, "wb", "write", bank)
                add_annotation(annotations, f"wb{bank}", activity, label, "write")
        elif kind == "activation_fill":
            label = name.split("_to_", 1)[0].replace("initial_", "")
            label = label.replace("_LN_SRAM", "").replace("_SRAM", "")
            for bank in (0, 1):
                activity = operand_activity(rows, core_start, start, end, "ab", "write", bank)
                add_annotation(annotations, f"ab{bank}", activity, label, "write")
        elif kind == "quant":
            label = name.removesuffix("_quant_to_bank")
            # Q/A/G target AB; K/V target WB.  Concurrent Softmax writes are
            # annotated separately below and must not be mislabelled as V.
            prefixes = ("wb",) if label in ("K", "V") else ("ab",)
            for prefix in prefixes:
                for bank in (0, 1):
                    activity = operand_activity(rows, core_start, start, end, prefix, "write", bank)
                    add_annotation(annotations, f"{prefix}{bank}", activity, label, "write")
        elif kind == "gelu_rtl":
            label = name.replace("FFN1_GELU_", "G_")
            for bank in (0, 1):
                activity = operand_activity(rows, core_start, start, end, "ab", "write", bank)
                add_annotation(annotations, f"ab{bank}", activity, label, "write")

    softmax = [event for event in data["intervals"] if event["kind"] == "softmax_rtl"]
    for label, groups in (("P_lo", range(32)), ("P_hi", range(32, 50))):
        selected = [event for event in softmax
                    if int(event["name"].rsplit("rg", 1)[1]) in groups]
        if not selected:
            continue
        start = min(event["start"] for event in selected)
        end = max(event["end"] for event in selected)
        for bank in (0, 1):
            activity = operand_activity(rows, core_start, start, end, "ab", "write", bank)
            add_annotation(annotations, f"ab{bank}", activity, label, "write")

    for window in data["ln_windows"]:
        if "LN1" not in window["name"]:
            continue
        for bank in (0, 1):
            activity = operand_activity(rows, core_start, window["start"], window["end"], "ab", "write", bank)
            add_annotation(annotations, f"ab{bank}", activity, "X1（LN1）", "write")
    return annotations


def draw_buffer_annotations(ax, annotations, total):
    for lane, items in annotations.items():
        for operation in ("read", "write"):
            operation_items = sorted((item for item in items if item["operation"] == operation),
                                     key=lambda value: (value["start"], value["end"]))
            # Merge overlapping producers, and also merge adjacent micro-tasks of the
            # same operand.  Their exact non-continuous traffic remains visible as stripes.
            clusters = []
            for item in operation_items:
                overlaps = clusters and item["start"] < clusters[-1]["end"]
                same_operand_run = (clusters and item["text"] in clusters[-1]["texts"]
                                    and item["start"] <= clusters[-1]["end"] + 160)
                if overlaps or same_operand_run:
                    clusters[-1]["end"] = max(clusters[-1]["end"], item["end"])
                    clusters[-1]["texts"].append(item["text"])
                    clusters[-1]["runs"].extend(item["runs"])
                else:
                    clusters.append({"start": item["start"], "end": item["end"],
                                     "texts": [item["text"]], "runs": list(item["runs"])})

            color = COLORS[f"buffer_{operation}"]
            offset = 0.16 if operation == "read" else -0.16
            for cluster in clusters:
                start, end = cluster["start"], cluster["end"]
                width = end - start
                y = Y[lane] + offset
                # Wide bars carry white labels.  Labels on narrow bars can extend
                # onto the white canvas, so use a dark colour to preserve contrast.
                ax.barh(y, width, left=start, height=0.28, color=color, alpha=0.94,
                        edgecolor="white", linewidth=0.55, zorder=4)
                if len(cluster["runs"]) > 1:
                    for stripe_start, stripe_end in sorted(cluster["runs"]):
                        ax.barh(y, stripe_end - stripe_start, left=stripe_start, height=0.28,
                                color="white", alpha=0.38, edgecolor="none", zorder=5)
                labels = list(dict.fromkeys(
                    text.replace("（Softmax）", "") for text in cluster["texts"]))
                label = "／".join(labels)
                if len(labels) > 1:
                    label += "（分组）"
                if width >= 300:
                    label = ("读 " if operation == "read" else "写 ") + label
                fontsize = 9 if width >= 500 else (8 if width >= 220 else 6)
                text_color = "white" if width >= 500 else "#111827"
                ax.text(start + width / 2, y, label, ha="center", va="center",
                        fontsize=fontsize, weight="bold", color=text_color, zorder=8, clip_on=True)


def draw_sram_read_annotations(ax, items, track_count):
    data_items = [item for item in items if not item["control"]]
    height = min(0.22, 0.72 / max(1, track_count))
    for item in data_items:
        offset = 0 if track_count == 1 else 0.28 - 0.56 * item["track"] / (track_count - 1)
        y = Y["weight"] + offset
        start, end = item["start"], item["end"]
        width = end - start
        ax.barh(y, width, left=start, height=height, color=COLORS["weight"], alpha=0.94,
                edgecolor="white", linewidth=0.55, zorder=4)
        if len(item["runs"]) > 1:
            for stripe_start, stripe_end in item["runs"]:
                ax.barh(y, stripe_end - stripe_start, left=stripe_start, height=height,
                        color="white", alpha=0.38, edgecolor="none", zorder=5)
        label = ("读 " if width >= 1000 else "") + item["label"]
        fontsize = 8 if width >= 1200 else (7 if width >= 600 else 6)
        text_color = "white" if width >= 600 else "#111827"
        ax.text(start + width / 2, y, label, ha="center", va="center", color=text_color,
                fontsize=fontsize, weight="bold", zorder=8, clip_on=True)

    # Descriptor fetches are control traffic, not matrix data.  Keep their exact
    # one-cycle timing as grey tick marks instead of exaggerating their widths.
    for item in items:
        if not item["control"]:
            continue
        for start, end in item["runs"]:
            ax.barh(Y["weight"] + 0.43, end - start, left=start, height=0.07,
                    color=COLORS["host"], edgecolor="none", zorder=6)


def main():
    data = json.loads(TIMELINE.read_text(encoding="utf-8"))
    compute_start, core_end = data["core_start"], data["core_end"]
    core_start = next(event["start"] for event in data["intervals"]
                      if event["name"] == "initial_X_to_AB0")
    total = core_end - core_start
    traffic = load_traffic(core_start, core_end)
    core_traffic = [row for row in traffic if row["cycle"] >= compute_start]
    traffic_summary = summarize_traffic(core_traffic, compute_start, core_end)
    display_summary = summarize_traffic(
        traffic, core_start, core_end, RESULT / "traffic_summary_with_init.json")

    fig, (ax, ax_read, ax_write) = plt.subplots(
        3, 1, figsize=(21, 17), sharex=True,
        gridspec_kw={"height_ratios": [9.2, 1.45, 1.45], "hspace": 0.14})

    initial_cycles = compute_start - core_start
    ax.barh(Y["stage"], initial_cycles, left=0, height=0.66, color=COLORS["host"],
            edgecolor="white", linewidth=1.2, zorder=3)
    ax.text(initial_cycles / 2, Y["stage"],
            f"初始 X／Wq\n{initial_cycles:,} cycles",
            ha="center", va="center", color="white", fontsize=7, weight="bold", zorder=4)

    stage_colors = ["#1D4ED8", "#C2410C", "#0F766E"]
    stage_labels = ["Attention＋AWc＋残差1＋LN1", "FFN1＋bias＋GELU＋G量化", "FFN2＋残差2＋LN2"]
    for index, stage in enumerate(data["stages"]):
        start = stage["start"] - core_start
        width = stage["end"] - stage["start"]
        ax.barh(Y["stage"], width, left=start, height=0.66,
                color=stage_colors[index], edgecolor="white", linewidth=1.2, zorder=3)
        ax.text(start + width / 2, Y["stage"],
                f"{stage_labels[index]}\n{width:,} cycles｜{width / 150:.3f} µs",
                ha="center", va="center", color="white", fontsize=10, weight="bold", zorder=4)

    for event in data["intervals"]:
        if event["end"] <= core_start or event["start"] >= core_end:
            continue
        lane, color = lane_for(event)
        if lane == "weight":
            continue  # Real accepted SRAM reads are drawn below instead of job-only windows.
        start = max(event["start"], core_start) - core_start
        end = min(event["end"], core_end) - core_start
        width = end - start
        if width <= 0:
            continue
        ax.barh(Y[lane], width, left=start, height=0.58, color=color,
                edgecolor="white", linewidth=0.55, alpha=0.94, zorder=3)
        dense_ffn_task = event["name"].startswith(("FFN1_", "FFN2_"))
        if lane != "softmax" and width >= 180 and not dense_ffn_task:
            label = short_name(event["name"])
            ax.text(start + width / 2, Y[lane], label, ha="center", va="center",
                    fontsize=7.5 if width < 600 else 8.5, color="white",
                    weight="bold" if width >= 700 else "normal", zorder=4, clip_on=True)

    # Preserve every measured micro-task rectangle, but label their scheduling groups
    # instead of overprinting fourteen FFN1 names or 112 FFN2 names.
    for half in (0, 1):
        for prefix, lane, label in (
                (f"FFN1_c{half}_r", "mxe", f"FFN1 c{half}\n7 个行块"),
                (f"FFN1_GELU_c{half}_r", "gelu", f"bias＋GELU＋量化 c{half}")):
            events = [event for event in data["intervals"]
                      if event["name"].startswith(prefix)]
            start = min(event["start"] for event in events) - core_start
            end = max(event["end"] for event in events) - core_start
            ax.text((start + end) / 2, Y[lane], label, ha="center", va="center",
                    fontsize=9, color="white", weight="bold", zorder=4)
    for row_offset in (0, 16, 32, 48, 64, 80, 96):
        events = [event for event in data["intervals"]
                  if event["name"].startswith(f"FFN2_r{row_offset}_")]
        start = min(event["start"] for event in events) - core_start
        end = max(event["end"] for event in events) - core_start
        ax.text((start + end) / 2, Y["mxe"], f"r{row_offset}", ha="center", va="center",
                fontsize=8, color="white", weight="bold", zorder=4)

    sram_read_items, sram_track_count = collect_sram_read_annotations(traffic, data, core_start)
    draw_sram_read_annotations(ax, sram_read_items, sram_track_count)

    softmax = [event for event in data["intervals"] if event["kind"] == "softmax_rtl"]
    if softmax:
        first = min(event["start"] for event in softmax) - core_start
        last = max(event["end"] for event in softmax) - core_start
        ax.annotate("50 个两行组交叠执行（QK_lo 32 组＋QK_hi 18 组）",
                    xy=((first + last) / 2, Y["softmax"]),
                    xytext=((first + last) / 2, Y["softmax"] + 0.58),
                    ha="center", va="bottom", fontsize=8, color=COLORS["softmax"],
                    arrowprops=dict(arrowstyle="-", color=COLORS["softmax"], linewidth=0.8))

    for window in data["ln_windows"]:
        start = window["start"] - core_start
        width = window["end"] - window["start"]
        ax.barh(Y["ln"], width, left=start, height=0.58, color=COLORS["ln"],
                edgecolor="white", linewidth=0.7, zorder=3)
        label = "残差1＋LN1" if "LN1" in window["name"] else "残差2＋LN2"
        ax.text(start + width / 2, Y["ln"], label, ha="center", va="center",
                fontsize=9, color="white", weight="bold", zorder=4)

    for prefix, bank, base in BUFFER_BANKS:
        conflicts = event_runs(
            traffic, core_start,
            lambda row, p=prefix, b=bank: row[f"{p}_read_bank"] == b and row[f"{p}_write_bank"] == b)
        for start, end in conflicts:
            ax.barh(Y[base], end - start, left=start, height=0.58,
                    color=COLORS["conflict"], edgecolor="none", zorder=6)
    draw_buffer_annotations(ax, collect_buffer_annotations(traffic, data, core_start), total)

    boundaries = [compute_start - core_start] + [stage["end"] - core_start for stage in data["stages"][:-1]]
    for axis in (ax, ax_read, ax_write):
        for boundary in boundaries:
            axis.axvline(boundary, color="#334155", linestyle="--", linewidth=1.0, alpha=0.55, zorder=2)
        axis.grid(axis="x", color="#CBD5E1", linewidth=0.55, alpha=0.65, zorder=0)
        axis.set_axisbelow(True)
        for spine in ("top", "right", "left"):
            axis.spines[spine].set_visible(False)
        axis.spines["bottom"].set_color("#94A3B8")

    ax.set_xlim(-120, total + 120)
    ax.set_ylim(-0.85, len(LANES) - 0.25)
    labels = []
    for name, label in LANES:
        if name.startswith(("ab", "wb")):
            stats = display_summary["buffers"][name.upper()]
            label += f"\nR {stats['read_entries']:,}／W {stats['write_entries']:,} Entries"
        labels.append(label)
    ax.set_yticks([Y[name] for name, _ in LANES])
    ax.set_yticklabels(labels, fontsize=9.5)
    ax.tick_params(axis="x", labelbottom=False)

    x = list(range(total + 1))
    read = series(traffic, core_start, core_end, "sram_read_bytes")
    total_write = series(traffic, core_start, core_end, "sram_write_bytes")
    init_write = series(traffic, core_start, core_end, "sram_init_write_bytes")
    normal_write = [total - init for total, init in zip(total_write, init_write)]
    for values in (read, normal_write, init_write, total_write):
        values.append(values[-1])

    ax_read.fill_between(x, 0, read, step="post", color=COLORS["buffer_read"], alpha=0.48, linewidth=0)
    ax_read.plot(x, read, drawstyle="steps-post", color=COLORS["buffer_read"], linewidth=0.65)
    ax_read.axhline(4, color="#64748B", linestyle=":", linewidth=0.8)
    ax_read.set_ylim(0, 4.8)
    ax_read.set_yticks([0, 1, 2, 3, 4])
    ax_read.set_ylabel("32 bit SysBus 读\nB/cycle", fontsize=10)
    ax_read.tick_params(labelsize=8)
    ax_read.text(0.995, 0.88, f"全程 DMA 读 {sum(read):,} B｜峰值 {max(read)} B/cycle",
                 transform=ax_read.transAxes, ha="right", va="top", fontsize=9, color="#1E3A8A")

    # Purple is intentionally far from the red same-Bank conflict marker.
    ax_write.fill_between(x, 0, normal_write, step="post", color=COLORS["sram_write"], alpha=0.48,
                          linewidth=0, label="DMA 写（紫）")
    ax_write.fill_between(x, normal_write, total_write, step="post", color=COLORS["host"], alpha=0.72,
                          linewidth=0, label="E203 host 写（灰）")
    ax_write.plot(x, total_write, drawstyle="steps-post", color=COLORS["sram_write_total"],
                  linewidth=0.65, label="合计写（深紫）")
    ax_write.axhline(4, color="#64748B", linestyle=":", linewidth=0.8)
    ax_write.set_ylim(0, 4.8)
    ax_write.set_yticks([0, 1, 2, 3, 4])
    ax_write.set_ylabel("32 bit SysBus 写\nB/cycle", fontsize=9.5)
    ax_write.tick_params(labelsize=8)
    ax_write.text(0.995, 0.88,
                  f"DMA 写 {sum(normal_write):,} B＋E203 host 写 {sum(init_write):,} B｜峰值 {max(total_write)} B/cycle",
                  transform=ax_write.transAxes, ha="right", va="top", fontsize=9, color=COLORS["sram_write_total"])
    ax_write.legend(loc="upper left", bbox_to_anchor=(0.005, 1.02), ncol=3, frameon=False, fontsize=8)
    ax_write.set_xticks(list(range(0, total + 1, 20000)))
    ax_write.set_xlabel(f"完整周期 / cycles（从 initial_X／Wq_start={core_start} 起归零）", fontsize=11, labelpad=8)

    top = ax.secondary_xaxis("top", functions=(lambda cycles: cycles / 150.0,
                                                lambda microseconds: microseconds * 150.0))
    top.set_xlabel("时间 / µs @ 150 MHz", fontsize=10, labelpad=8)
    top.tick_params(labelsize=8)

    fig.suptitle(TITLE, fontsize=20, weight="bold", y=0.978)
    fig.text(0.5, 0.951,
             f"全程 {total:,} cycles＝{total / 150:.6f} µs（含初始装载 {initial_cycles} cycles）｜"
             f"核心 {core_end - compute_start:,} cycles｜AB／WB 每次读写 66 B/Entry",
             ha="center", fontsize=11, color="#334155")
    if TIMING_NOTE:
        fig.text(0.5, 0.932, TIMING_NOTE, ha="center", fontsize=9.5, color="#64748B")
    fig.text(0.5, 0.018,
             "注：共享 SRAM 数据泳道为真实 32 bit SysBus 访问，绿=DMA 读数据、灰刻线=DMA 描述符；Buffer 蓝=读、橙=写；白色竖条纹=非连续／分组读写；红=同 Bank 冲突。"
             "GELU 链为 Q8.8 LUT512／Q20 RTL（4 lane、II=1）；FFN1 按 2 个列半区×7 个行块，FFN2 按 7 个行块×2 个列半区调度。",
             ha="center", fontsize=9.5, color="#475569")
    fig.legend(handles=[Patch(color=COLORS["mxe"], label="MXE"),
                        Patch(color=COLORS["quant"], label="量化"),
                        Patch(color=COLORS["weight"], label="共享 SRAM 读（绿）"),
                        Patch(color=COLORS["ln"], label="残差＋LN"),
                        Patch(color=COLORS["buffer_read"], label="Buffer 读"),
                        Patch(color=COLORS["buffer_write"], label="Buffer 写"),
                        Patch(color=COLORS["conflict"], label="同 Bank 冲突（红）"),
                        Patch(color=COLORS["sram_write"], label="SRAM 写（紫）")],
               loc="lower center", bbox_to_anchor=(0.5, 0.038), ncol=8, frameon=False, fontsize=9)
    fig.subplots_adjust(left=0.125, right=0.985, top=0.895, bottom=0.095)
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(OUTPUT, dpi=200, facecolor="white")
    fig.savefig(OUTPUT.with_suffix(".svg"), facecolor="white")
    print(f"FULL_ENCODER_SWIMLANE_2X2_PASS path={OUTPUT} total_cycles={total}")
    print(f"TRAFFIC_SUMMARY_{traffic_summary['status']} path={TRAFFIC_SUMMARY} "
          f"conflicts={sum(v['same_bank_read_write_conflicts'] for v in traffic_summary['buffers'].values())}")


if __name__ == "__main__":
    main()
