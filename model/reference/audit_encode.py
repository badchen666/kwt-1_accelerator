# coding=utf-8
"""Phase-3.1 mutual verification: host quantizer <-> golden datapath decode.

The project has NO host-side FP32->E4M3 quantizer (confirmed: quantization is
outside RTL/golden, our design freedom per spec v1.1 §7). So the mutual check
is a round-trip:

  float32 block --(our encoder, spec §7)--> (E4M3 bytes, E8M0 scale)
                --(golden decode_e4m3/e8m0)--> real values
                == mxfp8_sim.mxfp8_quant_dequant output (bit-exact)

Checks on every 32-element block of all GEMM weight tensors (K-axis blocks)
and phase-1 activation dumps (last-axis blocks), plus random arrays:
  1. byte-level round-trip equality with the simulator's dequant values
  2. scale byte never 0xFF (NaN), element byte never 0x7F (NaN encoding)
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "mxfp_ref", "model"))
from mxfp8.decode import decode_e4m3, e4m3_to_float  # noqa: E402

from kwt_golden import load_kwt1  # noqa: E402
from mxfp8_sim import e4m3_rint, mxfp8_quant_dequant  # noqa: E402

ROOT = os.path.dirname(os.path.abspath(__file__))


# ------------------------------------------------------------ byte encoder

def _grid():
    ent = [(0x00, 0.0)]
    for m in range(1, 8):
        ent.append((m, (m / 8.0) * 2.0 ** -6))
    for e in range(1, 16):
        for m in range(8):
            if e == 15 and m == 7:
                continue
            ent.append(((e << 3) | m, (1 + m / 8.0) * 2.0 ** (e - 7)))
    return ent


_VAL2BYTE = {}
for _c, _v in _grid():
    _VAL2BYTE[np.float32(_v)] = _c
    _VAL2BYTE[np.float32(-_v)] = _c | 0x80


def quantize_to_bytes(x, axis=-1):
    """Spec v1.1 §7 quantizer -> (bytes uint8 same shape, scales uint8 per block).

    Returns element bytes and per-block E8M0 scale bytes along `axis`.
    """
    x = np.asarray(x, dtype=np.float32)
    axis = axis % x.ndim
    k = x.shape[axis]
    pad = (-k) % 32
    xp = np.pad(x, [(0, pad) if i == axis else (0, 0) for i in range(x.ndim)])
    blocks = xp.reshape(xp.shape[:axis] + (-1, 32) + xp.shape[axis + 1:])
    b_axis = axis + 1  # block-internal 32-dim position (bug caught by round-trip)
    m = np.abs(blocks).max(axis=b_axis, keepdims=True)
    with np.errstate(divide="ignore"):
        e = np.ceil(np.log2(m / np.float32(448.0)))
    e = np.where(m > 0, e, np.float32(0.0))
    S = np.clip(e + np.float32(127.0), 0.0, 254.0).astype(np.uint8)
    scale = np.exp2(S.astype(np.float32) - np.float32(127.0))
    q = e4m3_rint(blocks / scale)                      # exact E4M3 values
    flat = q.reshape(-1, 32)
    by = np.empty(flat.shape, dtype=np.uint8)
    for i, row in enumerate(flat):                     # table lookup per element
        by[i] = [_VAL2BYTE[np.float32(v)] for v in row]
    nbytes = by.reshape(blocks.shape)
    return nbytes, np.squeeze(S, axis=b_axis), blocks.shape


def decode_blocks(nbytes, S, b_axis):
    """Golden-decode (bytes, scales) -> real values (float64, exact).

    nbytes: block layout (..., nblk, 32, ...); S: same layout minus the
    b_axis (block-internal 32) dimension. Vectorized via 256-entry LUT.
    """
    lut = np.array([e4m3_to_float(b) for b in range(256)])  # NaN for 0x7F/0xFF
    dec = lut[nbytes]
    assert not np.isnan(dec).any(), "NaN element encoding produced!"
    sv = np.exp2(S.astype(np.float64) - 127.0)
    sv = np.expand_dims(sv, axis=b_axis)
    return dec * sv


# ---------------------------------------------------------------- checking

def check_tensor(name, x, axis):
    x = np.asarray(x, dtype=np.float32)
    axis_r = axis % x.ndim
    nbytes, S, bshape = quantize_to_bytes(x, axis=axis_r)
    assert not (S == 0xFF).any(), f"{name}: scale 0xFF produced"
    assert not ((nbytes & 0x7F) == 0x7F).any(), f"{name}: NaN element byte"
    dec = decode_blocks(nbytes, S, b_axis=axis_r + 1)
    # reference: simulator dequant on the same padded block layout
    k = x.shape[axis_r]
    pad = (-k) % 32
    xp = np.pad(x, [(0, pad) if i == axis_r else (0, 0) for i in range(x.ndim)])
    ref = mxfp8_quant_dequant(xp, axis=axis_r)          # sim dequant (padded)
    refb = ref.reshape(bshape).astype(np.float64)
    same = (dec == refb) | ((dec == 0.0) & (refb == 0.0))
    n_bad = int((~same).sum())
    n_el = int(dec.size)
    nblk = int(flat_count(bshape))
    print(f"  {name:<22s} blocks={nblk:>7d}  mismatches={n_bad}")
    return n_bad, n_el, nblk


def flat_count(bshape):
    return bshape[-2] * int(np.prod(bshape[:-2] + bshape[-1:])) // 32 if False else \
        int(np.prod(bshape[:-1]))


def main():
    total_bad = total_el = total_blk = 0
    print("== weights (K-axis blocks, spec §7.1) ==")
    w = load_kwt1()
    tensors = [("patch_kernel", w["patch_kernel"]), ("head_kernel", w["head_kernel"])]
    for i, lay in enumerate(w["layers"]):
        for nm in ("wq", "wk", "wv", "wc", "w1", "w2"):
            tensors.append((f"L{i:02d}_{nm}", lay[nm]))
    for name, t in tensors:
        bad, nel, nblk = check_tensor(name, t, axis=0)
        total_bad += bad; total_el += nel; total_blk += nblk
    print("== activation dumps (last-axis blocks) ==")
    dump = os.path.join(ROOT, "golden", "activations")
    for f in sorted(os.listdir(dump)):
        if not f.endswith(".npy"):
            continue
        if not any(k in f for k in ("ln1_out", "ffn_out", "probs", "embed_in")) \
                and not f.endswith(("_v.npy", "_q.npy", "_k.npy")):
            continue
        bad, nel, nblk = check_tensor(f[:-4], np.load(os.path.join(dump, f)), axis=-1)
        total_bad += bad; total_el += nel; total_blk += nblk
    print("== random arrays (log-uniform magnitudes, both signs) ==")
    rng = np.random.default_rng(3)
    for t in range(5):
        mag = np.exp2(rng.uniform(-10, 8, (64, 64))).astype(np.float32)
        arr = mag * rng.choice([-1, 1], mag.shape).astype(np.float32)
        bad, nel, nblk = check_tensor(f"rand{t}", arr, axis=-1)
        total_bad += bad; total_el += nel; total_blk += nblk
    print(f"\n[verdict] {'PASS' if total_bad == 0 else 'FAIL'}: "
          f"{total_bad} mismatches over {total_el} elements / {total_blk} blocks")


if __name__ == "__main__":
    main()
