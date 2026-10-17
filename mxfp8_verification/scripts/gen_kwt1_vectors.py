# coding=utf-8
"""Generate KWT-1 real-tile test vectors for RTL (mxfp8_block_acc) review.

Each group = one GEMM output element's K-stream: a list of blocks
(a_bytes[32], scale_a, b_bytes[32], scale_b) quantized per spec v1.1 §7
(activations along their K axis, weights along axis 0 = K), plus the
expected FP32 bit pattern computed by the local golden StreamAccRef.

Coverage: patch (K=40), qkv / qk / comb / head (K=64), av (K=99),
ffn2 (K=256, long-stream), across layers 0/5/11 and several dump samples.

Output: golden/kwt1_tiles/vectors.json
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "mxfp_ref", "model"))
from mxfp8 import StreamAccRef  # noqa: E402

from audit_encode import quantize_to_bytes  # noqa: E402
from kwt_golden import gelu_exact, load_kwt1  # noqa: E402

ROOT = os.path.dirname(os.path.abspath(__file__))
DUMP = os.path.join(ROOT, "golden", "activations")
EVAL = os.path.join(ROOT, "golden", "eval12")
OUT = os.path.join(ROOT, "golden", "kwt1_tiles")
os.makedirs(OUT, exist_ok=True)

w = load_kwt1()
feats = np.load(os.path.join(EVAL, "feats.npy"))[:8]          # (8,98,40) MFCC


def _dump(sample_idx, name):
    for f in os.listdir(DUMP):
        if f.startswith(f"sample{sample_idx:02d}_") and f.endswith(f"_{name}.npy"):
            return np.load(os.path.join(DUMP, f))
    raise FileNotFoundError((sample_idx, name))


def _blocks_a(arr2d, axis):
    """Quantize a 2D operand; return (nbytes, S) in block layout."""
    nb, S, _ = quantize_to_bytes(arr2d, axis=axis)
    return nb, S


def _group(name, a_nb, a_S, a_idx, b_nb, b_S, b_idx, b_kaxis_last=False):
    """Assemble one group from quantized operands.

    a: activation — a_nb (M, nblk, 32), a_S (M, nblk); a_idx = row m
    b: weight (K axis 0): b_nb (nblk, 32, N), b_S (nblk, N); b_idx = col n
       or, when b_kaxis_last (qk's K operand): same layout as a; b_idx = row
    """
    groups_blocks = []
    a_row_b = a_nb[a_idx]          # (nblk, 32)
    a_row_s = a_S[a_idx]           # (nblk,)
    nblk = a_row_b.shape[0]
    ref = StreamAccRef()
    for i in range(nblk):
        if b_kaxis_last:
            b_blk = b_nb[b_idx, i]     # (32,)
            b_s = int(b_S[b_idx, i])
        else:
            b_blk = b_nb[i, :, b_idx]  # (32,)
            b_s = int(b_S[i, b_idx])
        a_blk = [int(x) for x in a_row_b[i]]
        b_lst = [int(x) for x in b_blk]
        ref.feed(a_blk, int(a_row_s[i]), b_lst, b_s, last=(i == nblk - 1))
        groups_blocks.append([bytes(a_blk).hex(), int(a_row_s[i]),
                              bytes(b_lst).hex(), b_s])
    pop = ref.pop()
    return {"name": name, "blocks": groups_blocks, "fp32_bits": pop.fp32_bits}


FULL = "--full" in sys.argv


def main():
    groups = []
    LAYERS = (0, 5, 11)
    w_layers = range(12) if FULL else LAYERS
    # pre-quantize weights (K axis = 0)
    wq = {}
    for i in w_layers:
        lay = w["layers"][i]
        wq[i] = {nm: _blocks_a(lay[nm], 0) for nm in ("wq", "wk", "wv", "wc", "w1", "w2")}
    head_nb, head_S = _blocks_a(w["head_kernel"], 0)
    patch_nb, patch_S = _blocks_a(w["patch_kernel"], 0)

    rng = np.random.default_rng(20261016)
    samples = range(8) if FULL else (0, 3)
    layers = range(12) if FULL else LAYERS
    for si in samples:
        # ---- patch: feats (98,40) K=40 (pad) x patch_kernel cols
        f_nb, f_S = _blocks_a(feats[si], -1)
        for m, n in ((0, 0), (50, 37)):
            groups.append(_group(f"s{si}_patch_m{m}_n{n}", f_nb, f_S, m,
                                 patch_nb, patch_S, n, ))
        # ---- per-layer tiles
        for li in layers:
            emb = _dump(si, "embed_in") if li == 0 else _dump(si, f"layer{li-1:02d}_ln2_out")
            x_nb, x_S = _blocks_a(emb, -1)
            m1, n1 = int(rng.integers(0, 99)), int(rng.integers(0, 64))
            m2, n2 = int(rng.integers(0, 99)), int(rng.integers(0, 64))
            for nm, m, n in (("wq", m1, n1), ("wv", m2, n2)):
                groups.append(_group(f"s{si}_L{li:02d}_{nm}_m{m}_n{n}", x_nb, x_S, m,
                                     wq[li][nm][0], wq[li][nm][1], n))
            # qk: q row . k row (both last-axis K=64)
            q_nb, q_S = _blocks_a(_dump(si, f"layer{li:02d}_q"), -1)
            k_nb, k_S = _blocks_a(_dump(si, f"layer{li:02d}_k"), -1)
            mq, nq = int(rng.integers(0, 99)), int(rng.integers(0, 99))
            groups.append(_group(f"s{si}_L{li:02d}_qk_m{mq}_n{nq}", q_nb, q_S, mq,
                                 k_nb, k_S, nq, b_kaxis_last=True))
            # av: probs row (K=99 pad) . v col (axis 0)
            p_nb, p_S = _blocks_a(_dump(si, f"layer{li:02d}_probs"), -1)
            v_nb, v_S = _blocks_a(_dump(si, f"layer{li:02d}_v"), 0)
            groups.append(_group(f"s{si}_L{li:02d}_av_m{mq}_n{nq}", p_nb, p_S, mq,
                                 v_nb, v_S, nq % 64))
            # comb: attn_out @ wc
            ao_nb, ao_S = _blocks_a(_dump(si, f"layer{li:02d}_attn_out"), -1)
            groups.append(_group(f"s{si}_L{li:02d}_comb_m{m1}_n{n1}", ao_nb, ao_S, m1,
                                 wq[li]["wc"][0], wq[li]["wc"][1], n1))
            # ffn1: ln1_out @ w1 (K=64); ffn2: GELU(preact) @ w2 (K=256, 8 blocks)
            l1_nb, l1_S = _blocks_a(_dump(si, f"layer{li:02d}_ln1_out"), -1)
            groups.append(_group(f"s{si}_L{li:02d}_ffn1_m{m1}_n{m1+100 if m1<156 else 200}",
                                 l1_nb, l1_S, m1,
                                 wq[li]["w1"][0], wq[li]["w1"][1],
                                 m1 + 100 if m1 < 156 else 200))
            gelu_in = gelu_exact(_dump(si, f"layer{li:02d}_ffn_preact"))
            fo_nb, fo_S = _blocks_a(gelu_in, -1)
            groups.append(_group(f"s{si}_L{li:02d}_ffn2_m{m2}_n{n2}", fo_nb, fo_S, m2,
                                 wq[li]["w2"][0], wq[li]["w2"][1], n2))
        # ---- head: layer11 ln2_out class row @ head (K=64)
        c_nb, c_S = _blocks_a(_dump(si, "layer11_ln2_out"), -1)
        for nh in (3, 11) if FULL else (3,):
            groups.append(_group(f"s{si}_head_cls_n{nh}", c_nb, c_S, 0, head_nb, head_S, nh))

    outname = "vectors_full.json" if FULL else "vectors.json"
    path = os.path.join(OUT, outname)
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"groups": groups}, f)
    print(f"[info] {len(groups)} groups written to {path}")
    nblk = {}
    for g in groups:
        nblk.setdefault(len(g["blocks"]), 0)
        nblk[len(g["blocks"])] += 1
    print(f"[info] block-count histogram: {dict(sorted(nblk.items()))}")


if __name__ == "__main__":
    main()
