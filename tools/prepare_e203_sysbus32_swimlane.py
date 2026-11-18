#!/usr/bin/env python3
"""Convert the final E203 cycle trace to the established swimlane plot inputs."""
from pathlib import Path
import json
import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
RESULT = ROOT / "sim" / "results" / "e203_sysbus32_swimlane" / "layer00"
df = pd.read_csv(RESULT / "sysbus32_cycle.csv")
summary = json.loads((RESULT / "summary.json").read_text(encoding="utf-8"))


def runs(column):
    cycles = df.loc[df[column].astype(bool), "cycle"].tolist()
    if not cycles:
        return []
    result = []
    start = previous = cycles[0]
    for cycle in cycles[1:]:
        if cycle != previous + 1:
            result.append((start, previous + 1))
            start = cycle
        previous = cycle
    result.append((start, previous + 1))
    return result


stages = {}
for stage, group in df.groupby("stage"):
    stages[int(stage)] = (int(group.cycle.min()), int(group.cycle.max()) + 1)

intervals = []


def add(name, kind, start, end):
    intervals.append({"name": name, "kind": kind, "start": int(start), "end": int(end)})


weight_names = ["initial_Wq_to_WB0", "Wk_to_WB1", "Wv_to_WB0", "Wc_to_WB1",
                "W1_lo_to_WB0", "W1_hi_to_WB1", "W2_lo_to_WB0", "W2_hi_to_WB1"]
for name, (start, end) in zip(weight_names, runs("weight")):
    add(name, "weight_fill", start, end)

activation_names = ["initial_X_to_AB0", "X1_LN_SRAM_to_AB0"] + [
    f"G_r{row}_SRAM_to_AB0" for row in (0, 16, 32, 48, 64, 80, 96)]
for name, (start, end) in zip(activation_names, runs("activation")):
    add(name, "activation_fill", start, end)

for name, (start, end) in zip(["Q", "K", "V", "A_lo", "A_hi"], runs("quant")):
    add(f"{name}_quant_to_bank", "quant", start, end)

ffn1_names = [f"FFN1_GELU_c{half}_r{row}"
              for half in (0, 1) for row in (0, 16, 32, 48, 64, 80, 96)]
for name, (start, end) in zip(ffn1_names, runs("gelu")):
    add(name, "gelu_rtl", start, end)

for name, (start, end) in zip(["Q", "K", "V", "O_lo", "O_hi"], runs("writeback")):
    add(f"{name}_streaming_writeback", "writeback", start, end)

for name, (start, end) in zip(["Softmax_rg0", "Softmax_rg32"], runs("softmax")):
    add(name, "softmax_rtl", start, end)

# Descriptor stages are measured scheduling windows; buffer traffic inside them
# is independently sampled from the real RTL read/write enables.
stage_mxe = {1: "Q", 2: "K", 3: "V", 4: "QK_lo", 5: "PV_lo",
             6: "QK_hi", 7: "PV_hi", 8: "Wc_lo", 9: "Wc_hi"}
for stage, name in stage_mxe.items():
    add(f"{name}_mxe", "mxe", *stages[stage])
for index, half in enumerate((0, 1)):
    for row_index, row in enumerate((0, 16, 32, 48, 64, 80, 96)):
        stage = 11 + index * 7 + row_index
        add(f"FFN1_c{half}_r{row}_mxe", "mxe", *stages[stage])
for row_index, row in enumerate((0, 16, 32, 48, 64, 80, 96)):
    first_stage = 27 + row_index * 17
    groups = 2 if row == 96 else 8
    stage = first_stage
    for group in range(groups):
        for half in (0, 1):
            add(f"FFN2_r{row}_g{group}_c{half}_mxe", "mxe", *stages[stage])
            stage += 1

initial_start = intervals[[x["name"] for x in intervals].index("initial_X_to_AB0")]["start"]
compute_start = int(summary["core_start_cycle"])
core_end = int(summary["done_cycle"])
ln_runs = runs("ln")
timeline = {
    "core_start": compute_start,
    "core_end": core_end,
    "stages": [
        {"name": "Attention+AWc+residual1+LN1", "start": compute_start, "end": stages[10][0]},
        {"name": "FFN1+bias+GELU+G_quant", "start": stages[10][0], "end": stages[25][0]},
        {"name": "FFN2+residual2+LN2", "start": stages[25][0], "end": core_end},
    ],
    "ln_windows": [
        {"name": "residual1+LN1", "start": ln_runs[0][0], "end": ln_runs[0][1]},
        {"name": "residual2+LN2", "start": ln_runs[1][0], "end": ln_runs[1][1]},
    ],
    "intervals": sorted(intervals, key=lambda event: (event["start"], event["end"], event["name"])),
}
(RESULT / "timeline.json").write_text(json.dumps(timeline, ensure_ascii=False, indent=2) + "\n",
                                      encoding="utf-8")

traffic = pd.DataFrame({
    "cycle": df.cycle,
    "sram_read_addr": df.address.where((df.accepted == 1) & (df.read == 1), 0xFFFFFFFF),
    "sram_read_bytes": ((df.accepted == 1) & (df.read == 1)).astype(int) * 4,
    "sram_write_bytes": ((df.accepted == 1) & (df.read == 0)).astype(int) * 4,
    "sram_init_write_bytes": ((df.accepted == 1) & (df.owner == 1)).astype(int) * 4,
    "ab_read_bank": df.ab_read_bank,
    "ab_read_bytes": (df.ab_read_bank >= 0).astype(int) * 66,
    "ab_write_bank": df.ab_write_bank,
    "ab_write_bytes": (df.ab_write_bank >= 0).astype(int) * 66,
    "wb_read_bank": df.wb_read_bank,
    "wb_read_bytes": (df.wb_read_bank >= 0).astype(int) * 66,
    "wb_write_bank": df.wb_write_bank,
    "wb_write_bytes": (df.wb_write_bank >= 0).astype(int) * 66,
})
traffic.to_csv(RESULT / "traffic.csv", index=False)
print(f"PREPARE_PASS intervals={len(intervals)} initial_start={initial_start} "
      f"core_start={compute_start} core_end={core_end} total={core_end-initial_start}")
