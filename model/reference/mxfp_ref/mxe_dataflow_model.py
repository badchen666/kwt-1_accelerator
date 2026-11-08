#!/usr/bin/env python3
"""32x16 MXFP8 array dataflow / bandwidth / performance model.

Mirrors the data-flow of ``rtl/mxfp8_mxe.v`` (exp/mxe-dataflow-dse branch):

  * 16 LLMT lanes, each ingesting one MX block = 32 x E4M3 + 1 x E8M0 scale.
  * A block (data_in + scale_data_in) is broadcast to all 16 lanes; a distinct
    weight block (weight_in + per-lane scale_weight_in) feeds each lane.
  * Row-reuse: A row blocks are written into ``u_rowbuf_sram`` during the load
    phase and replayed from it during subsequent N-tiles (S_STREAM_REUSE).
  * Weight ping-pong: per-lane 1-word double-bank ``u_weight_sram_bank{0,1}``.

This is an *analytical* model. It computes the theoretical peak, the per-cycle
bandwidth, the row/weight reuse factors and an effective TOPS that accounts for
tile-boundary bubbles. It does **not** run any RTL simulation and does **not**
launch a 4096x4096 campaign (see ``docs/plans/2026-06-25_dataflow_dse_plan.md``).

Run::

    python scripts/model/mxe_dataflow_model.py
    python scripts/model/mxe_dataflow_model.py --freq-ghz 1.0 --json out.json --csv out.csv
    python scripts/model/mxe_dataflow_model.py --gemm 4096,4096,4096

All bit-widths are tied to the RTL port declarations so the numbers are
traceable (see the ``RTL_REF`` markers).
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import sys
from dataclasses import dataclass, field, asdict
from typing import List, Dict, Any

# --------------------------------------------------------------------------- #
# RTL-derived constants. Source: rtl/mxfp8_mxe.v (and mxfp8_llmt.v / block_acc).
# Changing these means the RTL also changed; keep them in lock-step.
# --------------------------------------------------------------------------- #
LLMT_NUM = 16            # RTL_REF: mxfp8_mxe.v  localparam LLMT_NUM      = 16
BLOCK_FP8_NUM = 32       # RTL_REF: mxfp8_mxe.v  localparam BLOCK_FP8_NUM = 32  (OCP block size)
ELEM_W = 8               # E4M3 element width
SCALE_W = 8               # E8M0 shared-block scale width
LLMT_OUT_W = 32          # FP32 output width per lane
ROWBUF_ADDR_W = 7        # RTL_REF: mxfp8_mxe.v  localparam ROWBUF_ADDR_W = 7
ROWBUF_DEPTH = 1 << ROWBUF_ADDR_W   # 128 entries, each = data block + scale

# Per-cycle port widths (bits). RTL_REF: mxfp8_mxe.v ports.
DATA_IN_W = BLOCK_FP8_NUM * ELEM_W                 # 256  (1 input block)
SCALE_DATA_IN_W = SCALE_W                           # 8    (1 input scale, shared)
WEIGHT_IN_W = LLMT_NUM * BLOCK_FP8_NUM * ELEM_W     # 4096 (16 weight blocks)
SCALE_WEIGHT_IN_W = LLMT_NUM * SCALE_W             # 128  (16 per-lane weight scales)
DATA_OUT_W = LLMT_NUM * LLMT_OUT_W                  # 512  (16 FP32)

# A block (data + scale) and a per-lane weight block (data + scale) as the
# plan groups them.
A_BLOCK_W = DATA_IN_W + SCALE_DATA_IN_W                       # 264
W_BLOCK_W_PER_LANE = BLOCK_FP8_NUM * ELEM_W + SCALE_W          # 264
W_BLOCK_W_ALL = WEIGHT_IN_W + SCALE_WEIGHT_IN_W                # 4224  (16 lanes)
TOTAL_IN_W = DATA_IN_W + SCALE_DATA_IN_W + WEIGHT_IN_W + SCALE_WEIGHT_IN_W  # 4488

OPS_PER_MAC = 2          # 1 mul + 1 add
OPS_PER_CYCLE_PEAK = LLMT_NUM * BLOCK_FP8_NUM * OPS_PER_MAC   # 1024

# block_acc pipeline: II=1, latency ~8 cycles (acc_sum_exp_reg_d0..d3 exponent
# chain + front-end max32_exp/alignment/Wallace + tail fp32_pack 2-stage, see
# rtl/mxfp8_block_acc.v comment "Net pipeline_delta = +2 cycles ... II=1").
# This is a MODEL ASSUMPTION to be calibrated by impl-agent DC/cocotb; it only
# affects bubble accounting, not the steady-state peak.
BLOCK_ACC_DEPTH_DEFAULT = 8
# SWITCH_TILE gap between consecutive tiles (state machine S_SWITCH_TILE stays
# until mxe_calc_done / next valid_in). Conservatively 2 cycles.
SWITCH_GAP_DEFAULT = 2


@dataclass
class TileResult:
    K: int
    k_blocks: int
    cycles_issue: int           # cycles issuing blocks for one tile = ceil(K/32)
    outputs: int                # 16 FP32
    ops: int                    # 16 * K * 2
    peak_cycles: int            # ops / ops_per_cycle_peak  (== cycles_issue)
    in_bits_load: int           # external input bits/cycle during load phase
    in_bits_reuse: int          # external input bits/cycle during reuse phase
    out_bits_avg: float         # avg output bits/cycle over the tile


@dataclass
class GemmResult:
    M: int
    N: int
    K: int
    n_tiles_n: int
    k_blocks: int
    total_ops: int
    cycles_ideal: int           # M * ceil(N/16) * ceil(K/32)
    cycles_eff: int            # + per-tile bubble overhead
    tops_peak: float            # at given f, ignoring bubbles
    tops_eff: float             # including bubbles
    utilization: float
    a_reuse_factor: int         # n_tiles_n (A fetched once per row, reused)
    w_reuse_factor_cur: int     # 1 (W re-streamed every row in current RTL)
    w_reuse_factor_ideal: int   # M (W could be cached across rows)


@dataclass
class ModelReport:
    freq_ghz: float
    block_acc_depth: int
    switch_gap: int
    tile_overhead: int
    peak_tops: float
    bandwidth: Dict[str, Any]
    tiles: List[TileResult]
    gemms: List[GemmResult]
    rowbuf: Dict[str, Any]
    notes: List[str] = field(default_factory=list)


def ceil_div(a: int, b: int) -> int:
    return -(-a // b)


def tops_from(cycles: int, ops: int, freq_ghz: float) -> float:
    """TOPS = ops / (cycles / f)."""
    if cycles <= 0:
        return 0.0
    return ops * freq_ghz / cycles / 1000.0   # ops*1e9/cyc/1e12 = ops/cyc/1000 *f


# --------------------------------------------------------------------------- #
# Bandwidth (steady state).
# --------------------------------------------------------------------------- #
def bandwidth_table(freq_ghz: float) -> Dict[str, Any]:
    """Per-cycle port widths and 1 GHz-equivalent data rates (GB/s)."""
    def rate(bits: int) -> float:
        return bits * freq_ghz / 8.0          # GB/s = bit/cyc * 1e9 / 8 / 1e9

    rows = [
        ("data_in",          "1 input block (32xE4M3)",        DATA_IN_W,          "mxfp8_mxe.v:10"),
        ("scale_data_in",    "1 input E8M0 scale",             SCALE_DATA_IN_W,    "mxfp8_mxe.v:11"),
        ("weight_in",        "16 weight blocks (16x32xE4M3)",  WEIGHT_IN_W,        "mxfp8_mxe.v:13"),
        ("scale_weight_in",  "16 per-lane weight E8M0 scales", SCALE_WEIGHT_IN_W,  "mxfp8_mxe.v:14"),
        ("data_out",         "16 FP32 outputs",                DATA_OUT_W,         "mxfp8_mxe.v:16"),
    ]
    return {
        "freq_ghz": freq_ghz,
        "rows": [
            {"signal": s, "meaning": m, "bits": b, "gbs": round(rate(b), 3), "rtl": r}
            for s, m, b, r in rows
        ],
        "total_in_bits": TOTAL_IN_W,
        "total_in_gbs": round(rate(TOTAL_IN_W), 3),
        "load_phase_in_bits": A_BLOCK_W + W_BLOCK_W_ALL,     # A + W both stream
        "reuse_phase_in_bits": W_BLOCK_W_ALL,                 # only W streams
    }


# --------------------------------------------------------------------------- #
# Tile: A[1,K] x B[K,16] -> 16 FP32.
# --------------------------------------------------------------------------- #
def tile(K: int) -> TileResult:
    k_blocks = ceil_div(K, BLOCK_FP8_NUM)
    ops = LLMT_NUM * K * OPS_PER_MAC
    out_bits_avg = DATA_OUT_W / k_blocks      # 16 FP32 spread over k_blocks cycles
    return TileResult(
        K=K,
        k_blocks=k_blocks,
        cycles_issue=k_blocks,
        outputs=LLMT_NUM,
        ops=ops,
        peak_cycles=ceil_div(ops, OPS_PER_CYCLE_PEAK),
        in_bits_load=A_BLOCK_W + W_BLOCK_W_ALL,
        in_bits_reuse=W_BLOCK_W_ALL,
        out_bits_avg=out_bits_avg,
    )


# --------------------------------------------------------------------------- #
# Full GEMM with the current row-reuse schedule + bubble model.
# --------------------------------------------------------------------------- #
def gemm(M: int, N: int, K: int, freq_ghz: float, tile_overhead: int) -> GemmResult:
    n_tiles_n = ceil_div(N, LLMT_NUM)
    k_blocks = ceil_div(K, BLOCK_FP8_NUM)
    total_ops = 2 * M * N * K

    # Per A-row: 1 load phase + (n_tiles_n - 1) reuse phases, each k_blocks issue cycles.
    cycles_ideal = M * n_tiles_n * k_blocks
    # Bubble: one tile_overhead per tile (switch gap + drain wait via mxe_calc_done).
    cycles_eff = M * n_tiles_n * (k_blocks + tile_overhead)

    tops_peak = tops_from(cycles_ideal, total_ops, freq_ghz)
    tops_eff = tops_from(cycles_eff, total_ops, freq_ghz)
    util = cycles_ideal / cycles_eff if cycles_eff else 0.0

    return GemmResult(
        M=M, N=N, K=K,
        n_tiles_n=n_tiles_n,
        k_blocks=k_blocks,
        total_ops=total_ops,
        cycles_ideal=cycles_ideal,
        cycles_eff=cycles_eff,
        tops_peak=round(tops_peak, 4),
        tops_eff=round(tops_eff, 4),
        utilization=round(util, 4),
        a_reuse_factor=n_tiles_n,
        w_reuse_factor_cur=1,
        w_reuse_factor_ideal=M,
    )


def rowbuf_info() -> Dict[str, Any]:
    """Row buffer capacity / boundary analysis (RTL_REF: u_rowbuf_sram)."""
    entry_w = SCALE_W + DATA_IN_W          # 264 bit per entry (= A_BLOCK_W)
    cap_elements = ROWBUF_DEPTH * BLOCK_FP8_NUM   # 128 * 32 = 4096
    return {
        "depth_entries": ROWBUF_DEPTH,
        "addr_w": ROWBUF_ADDR_W,
        "entry_bits": entry_w,
        "total_bits": ROWBUF_DEPTH * entry_w,
        "capacity_elements": cap_elements,
        "k_max_one_pass": cap_elements,   # K > 4096 needs multi-pass / can't reuse
        "rtl_ref": "mxfp8_mxe.v u_rowbuf_sram (mxfp8_mxe_sram, ADDR_W=7)",
    }


def build_report(freq_ghz: float, block_acc_depth: int, switch_gap: int,
                 gemm_specs: List[tuple]) -> ModelReport:
    tile_overhead = block_acc_depth + switch_gap
    peak_tops = OPS_PER_CYCLE_PEAK * freq_ghz / 1000.0   # 1.024 @ 1 GHz

    tile_ks = sorted({4096, 512, 128, 32} | {k for _, _, k in gemm_specs})
    tiles = [tile(K) for K in tile_ks]
    gemms = [gemm(M, N, K, freq_ghz, tile_overhead) for (M, N, K) in gemm_specs]

    notes = [
        "Peak 1.024 TOPS @1GHz requires ALL of: valid_in every cycle, ping-pong "
        "weight bank no steady-state stall, 16 lanes issue/valid_out in lock-step, "
        "back-to-back K-groups (no full drain per group), input port wide enough "
        "(4488 b/cyc), output drain keeps pace. Any violation -> report effective.",
        "Row reuse is IMPLEMENTED in current RTL (rowbuf, S_STREAM_REUSE): A is "
        "fetched once per A-row and reused across all ceil(N/16) N-tiles.",
        "Weight reuse across M-rows is NOT implemented: B is re-streamed every "
        "A-row (W reuse factor = 1 today vs ideal = M). Biggest external-BW gap.",
        "scale_weight_in is already 16x8=128b per-lane in this branch (RFC-0001 applied).",
        "mxfp8_mxe_sram is a register model, NOT a real SRAM macro -> top area/power "
        "inflated; SRAM blackbox boundary needed (see RFC-0002).",
        f"tile_overhead = block_acc_depth({block_acc_depth}) + switch_gap({switch_gap}) "
        "= model assumption, calibrate via impl-agent DC/cocotb; affects bubbles only.",
        "rowbuf depth=128 entries == K=4096 exactly; K>4096 breaks single-pass reuse.",
    ]
    return ModelReport(
        freq_ghz=freq_ghz,
        block_acc_depth=block_acc_depth,
        switch_gap=switch_gap,
        tile_overhead=tile_overhead,
        peak_tops=round(peak_tops, 4),
        bandwidth=bandwidth_table(freq_ghz),
        tiles=tiles,
        gemms=gemms,
        rowbuf=rowbuf_info(),
        notes=notes,
    )


# --------------------------------------------------------------------------- #
# Pretty printing.
# --------------------------------------------------------------------------- #
def fmt(n: float) -> str:
    return f"{n:,.3f}"


def print_report(r: ModelReport, out=sys.stdout) -> None:
    w = out.write
    w("=" * 78 + "\n")
    w(f"MXFP8 32x16 Array Dataflow Model  (f={r.freq_ghz} GHz, "
      f"block_acc_depth={r.block_acc_depth}, switch_gap={r.switch_gap})\n")
    w("=" * 78 + "\n\n")

    w("-- Peak -----------------------------------------------------------------\n")
    w(f"  ops/cycle peak      = {LLMT_NUM} lanes x {BLOCK_FP8_NUM} MAC x {OPS_PER_MAC} = {OPS_PER_CYCLE_PEAK}\n")
    w(f"  peak TOPS           = {OPS_PER_CYCLE_PEAK} x {r.freq_ghz} GHz / 1000 = {fmt(r.peak_tops)} TOPS\n")
    w(f"  tile_overhead(bubble)= {r.tile_overhead} cyc (block_acc {r.block_acc_depth} + switch {r.switch_gap})\n\n")

    w("-- Per-cycle bandwidth (steady state) -----------------------------------\n")
    bw = r.bandwidth
    w(f"  {'signal':<18}{'bits/cyc':>10}{'GB/s':>10}  rtl\n")
    for row in bw["rows"]:
        w(f"  {row['signal']:<18}{row['bits']:>10}{row['gbs']:>10.3f}  {row['rtl']}\n")
    w(f"  {'total input':<18}{bw['total_in_bits']:>10}{bw['total_in_gbs']:>10.3f}\n")
    w(f"  load-phase  in b/cyc = {bw['load_phase_in_bits']}  (A {A_BLOCK_W} + W {W_BLOCK_W_ALL})\n")
    w(f"  reuse-phase in b/cyc = {bw['reuse_phase_in_bits']}  (W only; A comes from rowbuf)\n\n")

    w("-- Tile A[1,K] x B[K,16] -> 16 FP32 -------------------------------------\n")
    w(f"  {'K':>6}{'k_blk':>7}{'cyc_iss':>9}{'ops':>12}{'in_ld':>8}{'in_ru':>8}{'out_avg':>9}\n")
    for t in r.tiles:
        w(f"  {t.K:>6}{t.k_blocks:>7}{t.cycles_issue:>9}{t.ops:>12}"
          f"{t.in_bits_load:>8}{t.in_bits_reuse:>8}{t.out_bits_avg:>9.2f}\n")
    w("  (in_ld/in_ru = external input bits/cycle in load/reuse phase; "
      "out_avg = bits/cyc averaged over the tile)\n\n")

    w("-- Full GEMM (row-reuse schedule + bubble) ------------------------------\n")
    w(f"  {'M':>6}{'N':>6}{'K':>6}{'tilesN':>8}{'k_blk':>7}"
      f"{'cyc_ideal':>14}{'cyc_eff':>14}{'TOPS_pk':>9}{'TOPS_eff':>9}{'util':>7}\n")
    for g in r.gemms:
        w(f"  {g.M:>6}{g.N:>6}{g.K:>6}{g.n_tiles_n:>8}{g.k_blocks:>7}"
          f"{g.cycles_ideal:>14,}{g.cycles_eff:>14,}{g.tops_peak:>9.3f}"
          f"{g.tops_eff:>9.3f}{g.utilization:>7.3f}\n")
    w("\n")

    w("-- Reuse factors --------------------------------------------------------\n")
    for g in r.gemms:
        w(f"  {g.M}x{g.N}x{g.K}: A reuse={g.a_reuse_factor} (1 row -> N/16 tiles) | "
          f"W reuse cur={g.w_reuse_factor_cur} ideal={g.w_reuse_factor_ideal}\n")
    w("\n")

    w("-- Row buffer boundary --------------------------------------------------\n")
    rb = r.rowbuf
    w(f"  depth={rb['depth_entries']} entries x {rb['entry_bits']}b = {rb['total_bits']:,} b\n")
    w(f"  holds {rb['capacity_elements']} elements = K_max one-pass = {rb['k_max_one_pass']}\n")
    w(f"  rtl: {rb['rtl_ref']}\n\n")

    w("-- Notes / assumptions --------------------------------------------------\n")
    for i, n in enumerate(r.notes, 1):
        w(f"  {i}. {n}\n")
    w("=" * 78 + "\n")


# --------------------------------------------------------------------------- #
def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--freq-ghz", type=float, default=1.0, help="clock frequency in GHz (default 1.0)")
    p.add_argument("--block-acc-depth", type=int, default=BLOCK_ACC_DEPTH_DEFAULT,
                   help="block_acc pipeline depth, cycles (default 8, model assumption)")
    p.add_argument("--switch-gap", type=int, default=SWITCH_GAP_DEFAULT,
                   help="S_SWITCH_TILE gap cycles (default 2)")
    p.add_argument("--gemm", action="append", default=[], metavar="M,N,K",
                   help="add a GEMM size to the table (repeatable); e.g. --gemm 4096,4096,4096")
    p.add_argument("--json", metavar="PATH", help="write full report as JSON")
    p.add_argument("--csv", metavar="PATH", help="write GEMM table as CSV")
    args = p.parse_args(argv)

    specs = [tuple(int(x) for x in s.split(",")) for s in args.gemm]
    if not specs:
        specs = [
            (4096, 4096, 4096),  # contest full GEMM
            (4096, 4096, 512),
            (4096, 4096, 128),
            (1, 16, 4096),      # single tile
            (128, 128, 4096),
            (4096, 4096, 32),   # one-block K
        ]
    for s in specs:
        if len(s) != 3:
            p.error(f"--gemm expects M,N,K ; got {s}")

    report = build_report(args.freq_ghz, args.block_acc_depth, args.switch_gap, specs)
    print_report(report)

    if args.json:
        with open(args.json, "w") as f:
            json.dump(asdict(report), f, indent=2)
        print(f"# JSON  -> {args.json}", file=sys.stderr)
    if args.csv:
        with open(args.csv, "w", newline="") as f:
            wr = csv.writer(f)
            wr.writerow(["M", "N", "K", "n_tiles_n", "k_blocks", "cycles_ideal",
                         "cycles_eff", "tops_peak", "tops_eff", "utilization",
                         "a_reuse", "w_reuse_cur", "w_reuse_ideal"])
            for g in report.gemms:
                wr.writerow([g.M, g.N, g.K, g.n_tiles_n, g.k_blocks,
                             g.cycles_ideal, g.cycles_eff, g.tops_peak,
                             g.tops_eff, g.utilization, g.a_reuse_factor,
                             g.w_reuse_factor_cur, g.w_reuse_factor_ideal])
        print(f"# CSV  -> {args.csv}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
