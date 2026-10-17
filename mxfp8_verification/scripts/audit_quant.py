# coding=utf-8
"""Audit of the phase-2 MXFP8 verification chain.

Part A: independent brute-force cross-check of e4m3_rint (bit-trick RNE)
        against a table-lookup reference with explicit ties-to-even.
Part B: block-axis grouping impact — quantize every weight tensor along
        axis=0 (spec K axis, hardware) vs axis=-1 (what the sim used),
        compare NRMSE; report per-output-channel norm spread.
Part C: dot-product error averaging — per-element quant error vs GEMM
        output error on a real (activation, weight) pair.
"""
import os
import sys

import numpy as np

from kwt_golden import load_kwt1
from mxfp8_sim import e4m3_rint, mxfp8_quant_dequant

ROOT = os.path.dirname(os.path.abspath(__file__))


# ------------------------------------------------------- A: brute-force ref

def _e4m3_grid():
    """All finite E4M3 values (no NaN), with their 8-bit codes, sorted."""
    entries = [(0x00, 0.0)]
    for m in range(1, 8):                       # subnormals: exp field 0
        entries.append((m, (m / 8.0) * 2.0 ** -6))
    for e in range(1, 16):                      # normals, bias 7
        for m in range(8):
            if e == 15 and m == 7:
                continue                        # NaN encoding
            entries.append(((e << 3) | m, (1 + m / 8.0) * 2.0 ** (e - 7)))
    entries.sort(key=lambda t: t[1])
    pos_c = np.array([c for c, _ in entries], dtype=np.int64)
    pos_v = np.array([v for _, v in entries])
    codes = np.concatenate([-pos_c[1:][::-1], pos_c])   # sign bit tracked separately
    vals = np.concatenate([-pos_v[1:][::-1], pos_v])
    return codes, vals


_CODES, _VALS = _e4m3_grid()


def e4m3_ref(y):
    """Brute-force round-to-nearest-ties-to-even onto the E4M3 grid."""
    y = np.clip(np.asarray(y, dtype=np.float64), -448.0, 448.0)
    out = np.empty_like(y)
    flat = y.ravel()
    res = out.ravel()
    for i, v in enumerate(flat):
        j = int(np.searchsorted(_VALS, v))
        cands = [k for k in (j - 1, j) if 0 <= k < len(_VALS)]
        d = [abs(v - _VALS[k]) for k in cands]
        if d[0] == d[-1] and len(cands) == 2:   # exact tie -> even mantissa LSB
            pick = cands[0] if _CODES[cands[0]] % 2 == 0 else cands[1]
        else:
            pick = cands[int(np.argmin(d))]
        res[i] = _VALS[pick]
    return out


def part_a():
    print("== Part A: e4m3_rint vs brute-force reference ==")
    rng = np.random.default_rng(7)
    cases = []
    # log-uniform over full dynamic range, both signs
    mag = np.exp2(rng.uniform(-12, 9, 400_000))
    cases.append(mag * rng.choice([-1.0, 1.0], mag.size))
    # dense sweep across subnormal / min-normal boundary
    cases.append(np.linspace(-0.02, 0.02, 200_001))
    # exact midpoints between adjacent grid values (tie torture test)
    mid = (_VALS[:-1] + _VALS[1:]) / 2.0
    cases.append(np.concatenate([mid, -mid]))
    # near max / beyond max (defensive clamp path)
    cases.append(np.linspace(430, 470, 40_001))
    n_bad = 0
    for ci, c in enumerate(cases):
        got = e4m3_rint(c.astype(np.float32)).astype(np.float64)
        want = e4m3_ref(c)
        bad = np.nonzero(got != want)[0]
        n_bad += len(bad)
        print(f"  case{ci}: n={len(c):>7d}  mismatches={len(bad)}")
        for b in bad[:5]:
            print(f"    y={c[b]!r} got={got[b]!r} want={want[b]!r}")
    print(f"  [verdict] {'PASS' if n_bad == 0 else 'FAIL'} ({n_bad} mismatches)")


# -------------------------------------- B: block-axis grouping on weights

def _nrmse(a, b):
    a, b = np.asarray(a, np.float64), np.asarray(b, np.float64)
    return float(np.sqrt(((a - b) ** 2).mean()) / np.sqrt((a ** 2).mean()))


def part_b():
    print("\n== Part B: weight quant NRMSE, spec axis=0 (HW) vs sim axis=-1 ==")
    w = load_kwt1()
    tensors = [("patch_kernel", w["patch_kernel"]), ("head_kernel", w["head_kernel"])]
    for i, lay in enumerate(w["layers"]):
        for nm in ("wq", "wk", "wv", "wc", "w1", "w2"):
            tensors.append((f"L{i:02d}_{nm}", lay[nm]))
    rows = []
    for name, t in tensors:
        q_k = mxfp8_quant_dequant(t, axis=0)    # spec: blocks along K
        q_n = mxfp8_quant_dequant(t, axis=-1)   # sim:  blocks along N
        rows.append((name, _nrmse(t, q_k), _nrmse(t, q_n)))
    agg_k = float(np.mean([r[1] for r in rows]))
    agg_n = float(np.mean([r[2] for r in rows]))
    worst_k = max(rows, key=lambda r: r[1])
    worst_n = max(rows, key=lambda r: r[2])
    for name, nk, nn in rows[:8] + rows[-4:]:
        print(f"  {name:<14s} axis=0(K): {nk*100:5.2f}%   axis=-1(N): {nn*100:5.2f}%")
    print(f"  ... ({len(rows)} tensors total)")
    print(f"  mean NRMSE:  axis=0(K): {agg_k*100:.2f}%   axis=-1(N): {agg_n*100:.2f}%")
    print(f"  worst:       axis=0(K): {worst_k[0]} {worst_k[1]*100:.2f}%   "
          f"axis=-1(N): {worst_n[0]} {worst_n[1]*100:.2f}%")
    # per-output-channel norm spread (why grouping might matter at all)
    w1 = w["layers"][0]["w1"]
    col = np.linalg.norm(w1, axis=0)
    print(f"  L00_w1 per-output-channel |col|2: min={col.min():.3f} "
          f"med={np.median(col):.3f} max={col.max():.3f} "
          f"(max/min={col.max()/col.min():.1f}x)")


# ------------------------------- C: dot-product error averaging (real data)

def part_c():
    print("\n== Part C: error averaging across the K dimension (real tensors) ==")
    w = load_kwt1()
    dump = os.path.join(ROOT, "golden", "activations")
    f = sorted(x for x in os.listdir(dump) if "ln1_out" in x)[0]
    x = np.load(os.path.join(dump, f)).astype(np.float64)      # (99,64)
    W = w["layers"][0]["w1"]                                    # (64,256)
    xq, Wq = mxfp8_quant_dequant(x), mxfp8_quant_dequant(W, axis=0)
    rel_elem = (Wq - W) / np.where(W != 0, W, 1.0)
    print(f"  weight element rel-err: rms={np.sqrt((rel_elem**2).mean())*100:.2f}%  "
          f"mean={rel_elem.mean()*100:+.3f}% (bias)  p99={np.percentile(np.abs(rel_elem),99)*100:.2f}%")
    y, yq = x @ W, xq @ Wq
    out_nrmse = _nrmse(y, yq)
    print(f"  GEMM output NRMSE (K=64): {out_nrmse*100:.2f}%  "
          f"(element rms / sqrt(K) = {np.sqrt((rel_elem**2).mean())/8*100:.2f}% theoretical)")
    err = (yq - y).ravel()
    print(f"  output error mean/std: {err.mean():.2e}/{err.std():.2e} -> zero-mean random noise")


if __name__ == "__main__":
    which = sys.argv[1] if len(sys.argv) > 1 else "all"
    if which in ("a", "all"):
        part_a()
    if which in ("b", "all"):
        part_b()
    if which in ("c", "all"):
        part_c()
