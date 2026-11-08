#!/usr/bin/env python3
"""Inspect accepted shared-SRAM read addresses in the full-Encoder trace."""
import csv
import json
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESULT = ROOT / "results" / "encoder_full"


def classify(cycle, address):
    regions = (
        (0x00100, 0x00120, "DMA_descriptor"),
        (0x08000, 0x08080, "Zero"),
        (0x09000, 0x0F400, "X_MXFP8"),
        (0x10000, 0x14000, "Wq"),
        (0x14000, 0x18000, "Wk"),
        (0x18000, 0x1C000, "Wv"),
        (0x1C000, 0x20000, "Wc"),
        (0x20000, 0x26300, "Q_FP32"),
        (0x28000, 0x2E300, "K_FP32"),
        (0x30000, 0x38000, "V_FP32"),
        (0x46000, 0x4A000, "PV_lo_FP32"),
        (0x4A000, 0x4C300, "PV_hi_FP32"),
        (0x4D000, 0x55000, "G_chunk0_or_2_FP32"),
        (0x55000, 0x5D000, "G_chunk1_or_3_FP32"),
        (0x60000, 0x60080, "gamma1"),
        (0x60080, 0x60100, "beta1"),
        (0x60100, 0x60180, "bc"),
        (0x60400, 0x60480, "gamma2"),
        (0x60480, 0x60500, "beta2"),
        (0x60500, 0x60580, "b2"),
        (0x61000, 0x64200, "X_Q88"),
        (0x64200, 0x67400, "X1_Q88"),
        (0x7C000, 0x7C400, "b1"),
    )
    for start, end, label in regions:
        if start <= address < end:
            return label
    if 0x6C000 <= address < 0x7C000:
        offset = address & 0x7F
        if offset not in (0, 32, 64, 96):
            return "UNMAPPED"
        return "W2" if offset in (32, 96) else "W1"
    return "UNMAPPED"


def main():
    data = json.loads((RESULT / "timeline.json").read_text(encoding="utf-8"))
    core_start, core_end = data["core_start"], data["core_end"]
    reads = defaultdict(list)
    with (RESULT / "traffic.csv").open(newline="", encoding="utf-8") as stream:
        for row in csv.DictReader(stream):
            cycle = int(row["cycle"])
            size = int(row["sram_read_bytes"])
            if not size or not (core_start <= cycle < core_end):
                continue
            address = int(row["sram_read_addr"])
            reads[classify(cycle, address)].append((cycle, address, size))
    total = 0
    for label, items in sorted(reads.items(), key=lambda item: min(x[0] for x in item[1])):
        cycles = [item[0] for item in items]
        gaps = [b - a for a, b in zip(cycles, cycles[1:])]
        total += len(items)
        print(f"{label:22s} count={len(items):5d} bytes={sum(x[2] for x in items):7d} "
              f"first={cycles[0]:5d} last={cycles[-1]:5d} max_gap={max(gaps, default=0):4d} "
              f"addr=0x{min(x[1] for x in items):05X}..0x{max(x[1] for x in items):05X}")
    print(f"TOTAL accepted reads={total}; unmapped={len(reads['UNMAPPED'])}")
    if reads["UNMAPPED"]:
        print(reads["UNMAPPED"][:20])
        raise SystemExit(1)


if __name__ == "__main__":
    main()
