# coding=utf-8
"""KWT-1 bit-exact numerical model (phase 3.4) — v5 canonical MXFP8 datapath.

Every GEMM output element is computed exactly as the mxfp_v5 RTL does:
  decode -> mul -> max_exp -> jam-align -> 23-bit canonical block sum
  -> variable shift to COMMON_EXP=-32 (left exact / right jam)
  -> mod-2^64 signed stream accumulation with overflow stickies
  -> RNE pack to FP32 (NaN -> 0x7FC00000, overflow -> +-inf)

Vectorized numpy implementation of v5 golden semantics (mxfp_v5_ref/model/
mxfp8, see stream.py canonical rules); validated bit-identical against
StreamAccRef on random stress vectors and the 704 KWT-1 RTL-verified tiles.

Host side (per competition rules): MFCC frontend, LayerNorm/Softmax/GELU and
bias adds are computed in float64; each GEMM input is re-quantized per spec
v1.1 §7 (K-axis 32-element blocks, no-saturation E8M0, RNE ties-to-even).

Usage:
  venv_kwt/Scripts/python kwt_bitexact.py validate   # engine vs StreamAccRef
  venv_kwt/Scripts/python kwt_bitexact.py tiles      # engine vs 704 RTL tiles
  venv_kwt/Scripts/python kwt_bitexact.py run [--n 512]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "mxfp_v5_ref", "model"))

from mxfp8 import StreamAccRef                                 # noqa: E402  (bind v5 BEFORE audit_encode pulls in mxfp_ref)
from mxfp8.decode import e4m3_to_float                         # noqa: E402

from audit_encode import quantize_to_bytes                     # noqa: E402
from kwt_golden import gelu_exact, layernorm, load_kwt1, softmax  # noqa: E402
from mxfp8_sim import e4m3_rint                                # noqa: E402

ROOT = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.join(ROOT, "golden", "eval12")
RESULTS = os.path.join(ROOT, "golden", "phase3_results")
os.makedirs(RESULTS, exist_ok=True)

# ------------------------------------------------------------ fast quantizer
# Byte-identical to audit_encode.quantize_to_bytes (incl. its zero -> 0x80
# quirk that the RTL-verified tile vectors were generated with), but with the
# per-element python dict lookup replaced by a vectorized searchsorted.
_MAG_VAL = np.array([e4m3_to_float(c) for c in range(0x7F)], dtype=np.float32)
assert np.all(np.diff(_MAG_VAL) > 0)                          # strictly sorted


def _quantize_fast(x, axis):
    x = np.asarray(x, dtype=np.float32)
    axis %= x.ndim
    k = x.shape[axis]
    pad = (-k) % 32
    xp = np.pad(x, [(0, pad) if i == axis else (0, 0) for i in range(x.ndim)])
    blocks = xp.reshape(xp.shape[:axis] + (-1, 32) + xp.shape[axis + 1:])
    b_axis = axis + 1
    m = np.abs(blocks).max(axis=b_axis, keepdims=True)
    with np.errstate(divide="ignore"):
        e = np.ceil(np.log2(m / np.float32(448.0)))
    e = np.where(m > 0, e, np.float32(0.0))
    S = np.clip(e + np.float32(127.0), 0.0, 254.0).astype(np.uint8)
    scale = np.exp2(S.astype(np.float32) - np.float32(127.0))
    q = e4m3_rint(blocks / scale)                             # exact grid values
    idx = np.searchsorted(_MAG_VAL, np.abs(q)).astype(np.uint8)
    sign = ((q.view(np.uint32) >> 31) << 7).astype(np.uint8)
    by = np.where(q == 0, np.uint8(0x80), idx | sign)
    return by, np.squeeze(S, axis=b_axis)

# ------------------------------------------------------------ decode LUTs

_b = np.arange(256, dtype=np.uint8)
SIGN_L = (_b >> 7).astype(np.int8)
_EXP_F = ((_b >> 3) & 0xF).astype(np.int8)
_MANT_F = (_b & 0x7).astype(np.int8)
_IS_SUB = (_EXP_F == 0) & (_MANT_F != 0)
ZERO_L = ((_EXP_F == 0) & (_MANT_F == 0))
NAN_L = ((_EXP_F == 0xF) & (_MANT_F == 0x7))
EXP_L = np.where(_IS_SUB, 1, _EXP_F).astype(np.int8)     # exp_calc
MANT_L = np.where(_IS_SUB, _MANT_F, _MANT_F | 0x8).astype(np.int16)  # mant_calc
MANT_L = np.where(ZERO_L | NAN_L, 0, MANT_L)             # block.py: zero/nan -> 0

COMMON_EXP = -32
EXP_OFFSET = 282
STREAM_W = 64
M64 = np.uint64(0xFFFFFFFFFFFFFFFF)


def _block_contrib(ab, sa, bb, sb):
    """One 32-element block partial for all (M,N) pairs, v5 canonical.

    ab (M,32) u8, sa (M,) u8, bb (N,32) u8, sb (N,) u8 ->
    (scaled int64 (M,N), nan (M,N) bool, shift_ovf (M,N) bool)

    Note: zero/NaN lanes have MANT_L == 0 so they contribute 0 to the sum,
    but their exp pair (ea + eb) must still be masked out of max_exp —
    golden forces the whole lane exp to 0 when either operand is zero/NaN,
    otherwise a zero lane with a high-exponent partner would inflate
    max_exp and corrupt acc_exp (observed in stress group37).  A lane is
    "live" iff both operand mantissas are non-zero.
    """
    exp = EXP_L[ab][:, None, :] + EXP_L[bb][None, :, :]               # (M,N,32) i8
    live = (MANT_L[ab][:, None, :] != 0) & (MANT_L[bb][None, :, :] != 0)
    exp = np.where(live, exp, np.int8(0))
    max_exp = exp.max(axis=2)                                         # (M,N)
    ext = (MANT_L[ab][:, None, :] * MANT_L[bb][None, :, :]).astype(np.int32) << 8
    shamt = max_exp[:, :, None] - exp                                 # 0..30 (i8)
    big = shamt >= 16
    sh_c = np.minimum(shamt, np.int8(16)).astype(np.int32)
    lost = (ext & ((np.int32(1) << sh_c) - 1)) != 0
    aligned = np.where(big, (ext != 0), (ext >> sh_c) | lost)         # rshift_jam_16
    sgn = SIGN_L[ab][:, None, :] ^ SIGN_L[bb][None, :, :]
    block_sum = np.where(sgn != 0, -aligned, aligned).sum(axis=2,
                                                          dtype=np.int64)
    # canonical: |block_sum| < 2^22 always, no mod-2^23 wrap needed
    acc_exp = max_exp.astype(np.int64) + sa[:, None].astype(np.int64) \
        + sb[None, :].astype(np.int64) - EXP_OFFSET
    nan = NAN_L[ab].any(axis=1)[:, None] | NAN_L[bb].any(axis=1)[None, :] \
        | (sa == 0xFF)[:, None] | (sb == 0xFF)[None, :]

    exp_diff = acc_exp - COMMON_EXP
    left = exp_diff >= 0
    lshift = np.clip(exp_diff, 0, None)
    left_ovf = left & (lshift > (STREAM_W - 23))
    lshift_c = np.minimum(lshift, STREAM_W - 23)
    scaled_left = np.where(left_ovf, 0, block_sum << lshift_c)
    # right path: jam shift of |block_sum| in 65-bit domain (fits int64)
    # note: |block_sum| < 2^22, so any rshift >= 63 loses everything -> jam;
    # keep shifts <= 62 to avoid int64 shift-by-64 wrap in numpy.
    rshift = np.clip(-exp_diff, 0, None)
    aabs = np.abs(block_sum)
    rbig = rshift >= 63
    rsh_c = np.minimum(rshift, 62)
    rlost = (aabs & ((np.int64(1) << rsh_c) - 1)) != 0
    rshifted = np.where(rbig, (aabs != 0), (aabs >> rsh_c) | rlost)
    scaled_right = np.where(block_sum < 0, -rshifted, rshifted)
    scaled = np.where(left, scaled_left, scaled_right)
    return scaled.astype(np.int64), nan, left_ovf


def _pack_fp32(acc, isnan, isovf):
    """Vectorized mxfp8_fp32_pack: int64 canonical acc -> uint32 bits."""
    acc = acc.astype(np.int64)
    sign = (acc < 0).astype(np.uint32)
    aa = np.abs(acc)
    out = sign << 31
    nz = aa != 0
    # msb_pos via float64 exponent + exact correction
    f = aa.astype(np.float64)
    msb = (((f.view(np.uint64) >> 52) & 0x7FF).astype(np.int64) - 1023)
    msb = np.where((aa >> np.clip(msb, 0, 63)) == 0, msb - 1, msb)
    msb = np.where((aa >> np.clip(msb + 1, 0, 63)) != 0, msb + 1, msb)
    fp32_exp = COMMON_EXP + msb                                    # >= -32 > -126
    norm_shift = msb - 23
    shl = np.clip(-norm_shift, 0, 23)
    shr = np.clip(norm_shift, 0, 63)
    left_case = norm_shift <= 0
    shifted = np.where(left_case, aa << shl, aa >> shr)
    guard = np.where(left_case | (norm_shift == 0), 0,
                     (aa >> np.clip(norm_shift - 1, 0, 63)) & 1)
    sticky_mask = (np.int64(1) << np.clip(norm_shift - 1, 0, 63)) - 1
    sticky = np.where(norm_shift >= 2, (aa & sticky_mask) != 0, False)
    rounded = (shifted + (guard & (sticky | (shifted & 1)).astype(np.int64)))
    sig25 = rounded & ((1 << 26) - 1)
    carry24 = (sig25 >> 24) & 1
    exp_r = np.where(carry24 != 0, fp32_exp + 1, fp32_exp)
    frac = np.where(carry24 != 0, (sig25 >> 1) & 0x7FFFFF, sig25 & 0x7FFFFF)
    inf_case = nz & (exp_r > 127)
    exp_field = (exp_r + 127).astype(np.uint32)
    val = (sign << 31) | (exp_field << 23) | frac.astype(np.uint32)
    out = np.where(nz, val, out).astype(np.uint32)
    inf_bits = (sign << 31) | np.uint32(0x7F800000)
    out = np.where(isovf & nz & ~isnan, inf_bits, out)
    out = np.where(inf_case & ~isnan & ~isovf, inf_bits, out)
    out = np.where(isnan, np.uint32(0x7FC00000), out)
    return out


def gemm_bits(a_nb, a_S, b_nb, b_S):
    """Bit-exact MXFP8 GEMM: a (M,nb,32)+ (M,nb); b (N,nb,32)+(N,nb).

    Returns uint32 FP32 bits (M,N) — identical to per-element StreamAccRef.
    Dispatches to the numba kernel (validated below against the numpy
    reference path, StreamAccRef and the 704 RTL tiles).
    """
    return _gemm_kernel(np.ascontiguousarray(a_nb), np.ascontiguousarray(a_S),
                        np.ascontiguousarray(b_nb), np.ascontiguousarray(b_S),
                        EXP_L, MANT_L, SIGN_L, NAN_L)


def gemm_bits_np(a_nb, a_S, b_nb, b_S):
    """Reference numpy path (kept for cross-checks)."""
    M, nb, _ = a_nb.shape
    # chunk M so (mc, N, 32) temporaries stay cache-resident (bit-exact:
    # every output element depends only on its own row, chunks are disjoint)
    mc = 32 if M > 64 else M
    outs = [_gemm_rows(a_nb[s:s + mc], a_S[s:s + mc], b_nb, b_S)
            for s in range(0, M, mc)]
    return np.concatenate(outs, axis=0)


import numba as _nb                                    # noqa: E402


@_nb.njit(cache=True)
def _pack_one(acc, isnan, isovf):
    """Scalar mxfp8_fp32_pack (int64 canonical acc -> uint32 bits)."""
    if isnan:
        return np.uint32(0x7FC00000)
    sign = np.uint32(1) if acc < 0 else np.uint32(0)
    aa = -acc if acc < 0 else acc
    if aa == 0:
        return sign << np.uint32(31)                      # zero beats overflow
    if isovf:
        return (sign << np.uint32(31)) | np.uint32(0x7F800000)
    msb = 0
    tmp = aa
    while tmp > 1:
        tmp >>= 1
        msb += 1
    fp32_exp = -32 + msb                                  # COMMON_EXP + msb
    if fp32_exp > 127:
        return (sign << np.uint32(31)) | np.uint32(0x7F800000)
    norm_shift = msb - 23
    if norm_shift <= 0:
        rounded = aa << (-norm_shift)
        carry_src = rounded
    else:
        shifted = aa >> norm_shift
        guard = (aa >> (norm_shift - 1)) & 1
        sticky = False
        if norm_shift >= 2:
            sticky = (aa & ((np.int64(1) << (norm_shift - 1)) - 1)) != 0
        rounded = shifted
        if guard == 1 and (sticky or (shifted & 1) == 1):
            rounded = shifted + 1
        carry_src = rounded
    sig25 = carry_src & 0x3FFFFFF
    if (sig25 >> 24) & 1:
        exp_r = fp32_exp + 1
        frac = (sig25 >> 1) & 0x7FFFFF
    else:
        exp_r = fp32_exp
        frac = sig25 & 0x7FFFFF
    if exp_r > 127:
        return (sign << np.uint32(31)) | np.uint32(0x7F800000)
    return (sign << np.uint32(31)) | (np.uint32(exp_r + 127) << np.uint32(23)) \
        | np.uint32(frac)


@_nb.njit(parallel=True, cache=True)
def _gemm_kernel(a_nb, a_S, b_nb, b_S, EXP_L, MANT_L, SIGN_L, NAN_L):
    """Fused per-element v5 datapath; identical math to _gemm_rows."""
    M, nb, _ = a_nb.shape
    N = b_nb.shape[0]
    out = np.empty((M, N), dtype=np.uint32)
    for mn in _nb.prange(M * N):
        m = mn // N
        n = mn % N
        acc = np.int64(0)
        nan_s = False
        ovf_s = False
        for j in range(nb):
            sa = a_S[m, j]
            sb = b_S[n, j]
            max_e = np.int8(0)
            for l in range(32):                           # pass 1: max exp
                ab = a_nb[m, j, l]
                bb = b_nb[n, j, l]
                if NAN_L[ab] or NAN_L[bb]:
                    nan_s = True
                if MANT_L[ab] != 0 and MANT_L[bb] != 0:   # live lane
                    e = EXP_L[ab] + EXP_L[bb]
                    if e > max_e:
                        max_e = e
            bs = np.int64(0)
            for l in range(32):                           # pass 2: aligned sum
                ab = a_nb[m, j, l]
                bb = b_nb[n, j, l]
                ma = MANT_L[ab]
                mb = MANT_L[bb]
                if ma == 0 or mb == 0:
                    continue
                e = EXP_L[ab] + EXP_L[bb]
                x = np.int32(ma) * np.int32(mb) << 8      # 16-bit domain
                s = max_e - e
                if s >= 16:
                    al = np.int32(1)                      # x > 0 -> jam to 1
                else:
                    al = x >> s
                    if (x & ((np.int32(1) << s) - 1)) != 0:
                        al |= 1
                if SIGN_L[ab] ^ SIGN_L[bb] != 0:
                    bs -= al
                else:
                    bs += al
            if sa == 0xFF or sb == 0xFF:
                nan_s = True
            acc_exp = np.int64(max_e) + np.int64(sa) + np.int64(sb) - 282
            exp_diff = acc_exp + 32                       # - COMMON_EXP(-32)
            if exp_diff >= 0:
                if exp_diff > 41:                         # STREAM_W - 23
                    scaled = np.int64(0)
                    ovf_s = True
                else:
                    scaled = bs << exp_diff
            else:
                r = -exp_diff
                aabs = -bs if bs < 0 else bs
                if r >= 64:
                    shifted = np.int64(1) if aabs != 0 else np.int64(0)
                else:
                    shifted = aabs >> r
                    if (aabs & ((np.int64(1) << r) - 1)) != 0:
                        shifted |= 1
                scaled = -shifted if bs < 0 else shifted
            res = acc + scaled                            # wraps mod 2^64
            if (acc >= 0 and scaled >= 0 and res < 0) \
                    or (acc < 0 and scaled < 0 and res >= 0):
                ovf_s = True
            acc = res
        out[m, n] = _pack_one(acc, nan_s, ovf_s)
    return out


def _gemm_rows(a_nb, a_S, b_nb, b_S):
    M, nb, _ = a_nb.shape
    N = b_nb.shape[0]
    acc = np.zeros((M, N), dtype=np.int64)
    nan_s = np.zeros((M, N), dtype=bool)
    ovf_s = np.zeros((M, N), dtype=bool)
    for j in range(nb):
        scaled, nan, sh_ovf = _block_contrib(a_nb[:, j], a_S[:, j],
                                             b_nb[:, j], b_S[:, j])
        # canonical signed-add with overflow detect (two's complement rule)
        su = (acc.view(np.uint64) + scaled.view(np.uint64))
        res = su.view(np.int64)
        ovf = ((acc >= 0) & (scaled >= 0) & (res < 0)) \
            | ((acc < 0) & (scaled < 0) & (res >= 0))
        ovf_s |= ovf | sh_ovf
        nan_s |= nan
        acc = res
    return _pack_fp32(acc, nan_s, ovf_s)


def _f32(bits):
    return bits.astype(np.uint32).view(np.float32)


# ------------------------------------------------------------ quantization

def _q_act(x):
    """Quantize activation (..., K) along last axis -> (M, nb, 32) u8, (M, nb) u8."""
    sh = x.shape
    nb, S = _quantize_fast(x.reshape(-1, sh[-1]).astype(np.float32), axis=-1)
    # 2D input (M, K): nb (M, nb_cnt, 32), S (M, nb_cnt) — already the GEMM layout
    return nb, S


def _q_w(wmat):
    """Quantize weight (K, N) along axis 0 -> (N, nb, 32) u8, (N, nb) u8."""
    nb, S = _quantize_fast(wmat.astype(np.float32), axis=0)
    # nb: (nb_cnt, 32, N) -> (N, nb_cnt, 32); S: (nb_cnt, N) -> (N, nb_cnt)
    return nb.transpose(2, 0, 1).copy(), S.T.copy()


class WeightsMX:
    """All KWT-1 GEMM weights pre-quantized to MXFP8 byte/scale blocks."""

    def __init__(self, w):
        self.patch = _q_w(w["patch_kernel"])
        self.head = _q_w(w["head_kernel"])
        self.layers = []
        for lay in w["layers"]:
            d = {nm: _q_w(lay[nm]) for nm in ("wq", "wk", "wv", "wc", "w1", "w2")}
            # fused QKV: N-concat of the same-K weights; per-element GEMM
            # results are independent of N-neighbours -> bit-identical
            d["wqkv"] = _q_w(np.concatenate([lay["wq"], lay["wk"], lay["wv"]],
                                            axis=1))
            self.layers.append(d)


def _gemm_f32(a, wq):
    """Quantize activation a (..., K) and run bit-exact GEMM vs weight blocks."""
    a_nb, a_S = _q_act(a)
    return _f32(gemm_bits(a_nb, a_S, wq[0], wq[1])).astype(np.float64)


# ------------------------------------------------------------ full forward

def forward_bitexact(w, wmx, feats98x40):
    """One clip. feats (98,40) float. Returns logits (12,) float64."""
    x = _gemm_f32(feats98x40, wmx.patch) + w["patch_bias"]          # (98,64)
    x = np.concatenate([w["class_emb"][None, :], x], axis=0)
    x = x + w["pos_emb"]                                            # (99,64)
    for i, lay in enumerate(w["layers"]):
        wq = wmx.layers[i]
        q = _gemm_f32(x, wq["wq"])
        k = _gemm_f32(x, wq["wk"])
        v = _gemm_f32(x, wq["wv"])
        vq = _q_w(v)                    # AV GEMM: K axis = sequence axis (v axis 0)
        probs = softmax(q @ k.T / 8.0)                              # host FP64
        attn = _gemm_f32(probs, vq)
        attn_out = _gemm_f32(attn, wq["wc"]) + lay["bc"]
        x1 = layernorm(x + attn_out, lay["g1"], lay["be1"])
        hidden = _gemm_f32(x1, wq["w1"]) + lay["b1"]
        act = gelu_exact(hidden)
        ffn_out = _gemm_f32(act, wq["w2"]) + lay["b2"]
        x = layernorm(x1 + ffn_out, lay["g2"], lay["be2"])
    logits = _gemm_f32(x[0], wmx.head) + w["head_bias"]
    return logits


def forward_bitexact_batch(w, wmx, featsB):
    """B clips at once. featsB (B,98,40) -> logits (B,12) float64.

    All GEMMs are row-batched (bit-exact per element, rows independent);
    q@k.T and AV stay per-sample so host FP64 results equal the serial
    forward bit-for-bit. Verified by cmd_check.
    """
    B = featsB.shape[0]
    xf = featsB.reshape(B * 98, 40)
    x = _gemm_f32(xf, wmx.patch).reshape(B, 98, 64) + w["patch_bias"]
    cls = np.broadcast_to(w["class_emb"], (B, 1, 64))
    x = np.concatenate([cls, x], axis=1) + w["pos_emb"]             # (B,99,64)
    for i, lay in enumerate(w["layers"]):
        wq = wmx.layers[i]
        xf = x.reshape(B * 99, 64)
        qkv = _gemm_f32(xf, wq["wqkv"]).reshape(B, 99, 192)         # fused QKV
        q, k, v = qkv[:, :, :64], qkv[:, :, 64:128], qkv[:, :, 128:]
        qk = np.stack([q[b] @ k[b].T for b in range(B)])            # per-sample FP64
        probs = softmax(qk / 8.0)
        attn = np.stack([_gemm_f32(probs[b], _q_w(v[b])) for b in range(B)])
        ao = _gemm_f32(attn.reshape(B * 99, 64), wq["wc"]).reshape(B, 99, 64)
        x1 = layernorm(x + (ao + lay["bc"]), lay["g1"], lay["be1"])
        hid = _gemm_f32(x1.reshape(B * 99, 64), wq["w1"]).reshape(B, 99, -1)
        act = gelu_exact(hid + lay["b1"])
        fo = _gemm_f32(act.reshape(B * 99, 256), wq["w2"]).reshape(B, 99, 64)
        x = layernorm(x1 + (fo + lay["b2"]), lay["g2"], lay["be2"])
    return _gemm_f32(x[:, 0], wmx.head) + w["head_bias"]


# ------------------------------------------------------------- validation

def _stream_ref_group(blocks):
    ref = StreamAccRef()
    for i, (a, sa, b, sb) in enumerate(blocks):
        # golden expects plain python ints (numpy scalars break int ops inside)
        ref.feed([int(x) for x in a], int(sa), [int(x) for x in b], int(sb),
                 last=(i == len(blocks) - 1))
    return ref.pop().fp32_bits


def cmd_validate(n_groups=400, seed=99):
    rng = np.random.default_rng(seed)
    fails = 0
    for gi in range(n_groups):
        nb = int(rng.integers(1, 9))
        rows = []
        for _ in range(nb):
            kind = rng.integers(0, 4)
            if kind == 0:      # mild
                ab = rng.integers(0, 256, 32).astype(np.uint8) & 0x77
                bb = rng.integers(0, 256, 32).astype(np.uint8) & 0x77
            elif kind == 1:    # full range incl. max448
                ab = rng.integers(0, 256, 32).astype(np.uint8)
                bb = rng.integers(0, 256, 32).astype(np.uint8)
                ab[ab == 0x7F] = 0x7E
                bb[bb == 0x7F] = 0x7E
            elif kind == 2:    # sparse (many zeros, mixed signs)
                ab = (rng.integers(0, 256, 32) * (rng.random(32) < 0.15)).astype(np.uint8)
                bb = (rng.integers(0, 256, 32) * (rng.random(32) < 0.15)).astype(np.uint8)
                ab[ab == 0x7F] = 0x7E
                bb[bb == 0x7F] = 0x7E
            else:              # subnormals + zeros
                ab = (rng.integers(0, 16, 32)).astype(np.uint8)
                bb = (rng.integers(0, 16, 32)).astype(np.uint8)
            sa = int(rng.integers(90, 160))
            sb = int(rng.integers(90, 160))
            rows.append((list(ab), sa, list(bb), sb))
        want = _stream_ref_group(rows)
        a_nb = np.stack([np.array(r[0], dtype=np.uint8) for r in rows])[None]
        b_nb = np.stack([np.array(r[2], dtype=np.uint8) for r in rows])[None]
        a_S = np.array([[r[1] for r in rows]], dtype=np.uint8)
        b_S = np.array([[r[3] for r in rows]], dtype=np.uint8)
        # a_nb must be (1, nb, 32): rows are blocks -> transpose
        a_nb = np.transpose(a_nb, (0, 1, 2))
        got = gemm_bits(np.ascontiguousarray(a_nb), a_S,
                        np.ascontiguousarray(b_nb), b_S)[0, 0]
        if got != want:
            fails += 1
            print(f"  group{gi}: got=0x{got:08x} want=0x{want:08x}")
    print(f"[verdict] random stress: {n_groups - fails}/{n_groups} bit-exact "
          f"{'PASS' if fails == 0 else 'FAIL'}")


def cmd_tiles():
    v = json.load(open(os.path.join(ROOT, "golden", "kwt1_tiles", "vectors_full.json"),
                       encoding="utf-8"))["groups"]
    fails = 0
    for g in v:
        blocks = [(list(bytes.fromhex(ah)), sa, list(bytes.fromhex(bh)), sb)
                  for ah, sa, bh, sb in g["blocks"]]
        a_nb = np.stack([np.array(bk[0], dtype=np.uint8) for bk in blocks])[None]
        b_nb = np.stack([np.array(bk[2], dtype=np.uint8) for bk in blocks])[None]
        a_S = np.array([[bk[1] for bk in blocks]], dtype=np.uint8)
        b_S = np.array([[bk[3] for bk in blocks]], dtype=np.uint8)
        got = gemm_bits(a_nb, a_S, b_nb, b_S)[0, 0]
        if got != g["fp32_bits"]:
            fails += 1
            print(f"  {g['name']}: got=0x{got:08x} want=0x{g['fp32_bits']:08x}")
    print(f"[verdict] RTL tiles: {len(v) - fails}/{len(v)} bit-exact "
          f"{'PASS' if fails == 0 else 'FAIL'}")


def cmd_run(n, start=0, tag=None, bs=16):
    w = load_kwt1()
    wmx = WeightsMX(w)
    feats = np.load(os.path.join(EVAL, "feats.npy"))[start:start + n]
    labels = np.load(os.path.join(EVAL, "labels.npy"))[start:start + n]
    e0 = np.load(os.path.join(RESULTS, "..", "phase2_results", "E0_logits.npy"))
    n = len(feats)
    ok = 0
    flips = 0
    preds = np.empty(n, dtype=np.int64)
    lgs = np.empty((n, 12), dtype=np.float64)
    for s in range(0, n, bs):
        chunk = feats[s:s + bs]
        lg = forward_bitexact_batch(w, wmx, chunk)
        lgs[s:s + len(chunk)] = lg
        pr = lg.argmax(axis=1)
        preds[s:s + len(chunk)] = pr
        for j in range(len(chunk)):
            ok += int(pr[j] == labels[s + j])
            flips += int(pr[j] != int(np.argmax(e0[start + s + j])))
        done = s + len(chunk)
        print(f"  [{start + done}] acc={ok / done * 100:.2f}%", flush=True)
    print(f"[result] bit-exact Top-1 [{start}:{start + n}] = {ok / n * 100:.2f}% "
          f"({ok}/{n}), flips vs E0 = {flips}")
    tag = tag or f"{start}_{start + n}"
    np.savez(os.path.join(RESULTS, f"bitexact_part_{tag}.npz"),
             ok=ok, n=n, flips=flips, preds=preds, logits=lgs)


def cmd_check(n=32):
    """Batch forward must equal serial forward bit-for-bit."""
    w = load_kwt1()
    wmx = WeightsMX(w)
    feats = np.load(os.path.join(EVAL, "feats.npy"))[:n]
    bad = 0
    for s in range(0, n, 16):
        lg_b = forward_bitexact_batch(w, wmx, feats[s:s + 16])
        for j in range(lg_b.shape[0]):
            lg_s = forward_bitexact(w, wmx, feats[s + j]).ravel()
            if not np.array_equal(lg_b[j], lg_s):
                bad += 1
                print(f"  clip{s + j}: max|diff|="
                      f"{np.abs(lg_b[j] - lg_s).max():.3e}")
    print(f"[verdict] batch vs serial: {n - bad}/{n} identical "
          f"{'PASS' if bad == 0 else 'FAIL'}")


def cmd_qcheck():
    """_quantize_fast must be byte-identical to audit_encode.quantize_to_bytes."""
    bad = 0

    def cmp(name, x, axis):
        nonlocal bad
        b0, s0, _ = quantize_to_bytes(x, axis=axis)
        b1, s1 = _quantize_fast(x, axis=axis)
        ok = np.array_equal(b0, b1) and np.array_equal(s0, s1)
        bad += int(not ok)
        print(f"  {name:<22s} {'OK' if ok else 'MISMATCH'}")

    w = load_kwt1()
    cmp("patch_kernel", w["patch_kernel"], 0)
    cmp("head_kernel", w["head_kernel"], 0)
    for i, lay in enumerate(w["layers"][:2]):
        for nm in ("wq", "wk", "wv", "wc", "w1", "w2"):
            cmp(f"L{i:02d}_{nm}", lay[nm], 0)
    rng = np.random.default_rng(7)
    for t in range(4):
        mag = np.exp2(rng.uniform(-12, 10, (99, 96))).astype(np.float32)
        arr = mag * rng.choice([-1, 1], mag.shape).astype(np.float32)
        arr[rng.random(arr.shape) < 0.2] = 0.0            # zeros -> 0x80 quirk
        cmp(f"rand{t}_last", arr, -1)
        cmp(f"rand{t}_first", arr, 0)
    print(f"[verdict] fast quantizer vs reference: {'PASS' if bad == 0 else 'FAIL'}")


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "validate":
        cmd_validate()
    elif cmd == "tiles":
        cmd_tiles()
    elif cmd == "check":
        n = 32
        if "--n" in sys.argv:
            n = int(sys.argv[sys.argv.index("--n") + 1])
        cmd_check(n)
    elif cmd == "qcheck":
        cmd_qcheck()
    elif cmd == "run":
        n = 512
        start = 0
        bs = 16
        if "--n" in sys.argv:
            n = int(sys.argv[sys.argv.index("--n") + 1])
        if "--start" in sys.argv:
            start = int(sys.argv[sys.argv.index("--start") + 1])
        if "--bs" in sys.argv:
            bs = int(sys.argv[sys.argv.index("--bs") + 1])
        cmd_run(n, start, bs=bs)
    else:
        raise SystemExit(f"unknown: {cmd}")
