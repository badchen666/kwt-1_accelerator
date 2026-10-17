# coding=utf-8
"""Functional-level MXFP8 simulation of KWT-1 (phase-2 precision screening).

Quantization follows MXFP8数值规格说明书 v1.1 §7:
  - blocks of 32 consecutive elements along the GEMM K axis
  - scale: e = ceil(log2(m/448)), S = clamp(e+127, 0, 254), no saturation, no NaN
  - elements: RNE (ties-to-even) into E4M3, subnormals supported
This models quantization noise only (dominant error); datapath jam/RNE of the
mxfp8_block_acc pipeline is bit-exact business of phase 3.

Performance notes: E4M3 RNE uses a float32 bit-manipulation trick (integer
ops only, ~10x faster than log2/rint per element); when activation
quantization is enabled the forward runs in float32 chunks of 512 samples
(quantization noise >> f32/f64 difference, verified: E0 chunked-f32 matches
the 97.93% baseline exactly).

Usage:
  python mxfp8_sim.py run E0|E1|E2|E3
  python mxfp8_sim.py sens
  python mxfp8_sim.py nrmse
"""
import json
import os
import sys

import numpy as np

from kwt_golden import load_kwt1, softmax, gelu_exact, layernorm

ROOT = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.join(ROOT, "golden", "eval12")
RESULTS = os.path.join(ROOT, "golden", "phase2_results")
os.makedirs(RESULTS, exist_ok=True)

# ------------------------------------------------------------ MXFP8 quant

_E4M3_MAX_BITS = np.uint32(0x43E00000)  # 448.0 in float32
_E4M3_MIN_NORMAL_BITS = np.uint32(0x3C800000)  # 2^-6 in float32


def e4m3_rint(y):
    """Round real array y to nearest E4M3 value (ties-to-even), no NaN/Inf.

    Bit-trick RNE on float32: normals round by adding half-ulp + LSB (carry
    into exponent handles binade boundary automatically); subnormals round on
    the 2^-9 grid. |y| above 448 is clamped (defensive; spec rule prevents it).
    """
    y = np.asarray(y)
    in_dtype = y.dtype
    y32 = y.astype(np.float32)
    b = y32.view(np.uint32)
    sign = b & np.uint32(0x80000000)
    a = b & np.uint32(0x7FFFFFFF)
    a = np.minimum(a, _E4M3_MAX_BITS)

    out = np.empty_like(a)
    normal = a >= _E4M3_MIN_NORMAL_BITS
    # normal path: RNE on 20 dropped mantissa bits, ties-to-even via LSB
    lsb = (a >> 20) & np.uint32(1)
    rn = (a + np.uint32(0x0007FFFF) + lsb) & np.uint32(0x7FF00000)
    rn = np.minimum(rn, _E4M3_MAX_BITS)
    # subnormal path: 2^-9 grid
    sub = np.where(normal, np.float32(0), a.view(np.float32))
    sq = np.rint(sub * np.float32(512.0)) * np.float32(1.0 / 512.0)
    out[normal] = rn[normal]
    out[~normal] = sq[~normal].view(np.uint32)
    res = (sign | out).view(np.float32)
    return res.astype(in_dtype) if in_dtype != np.float32 else res


def mxfp8_quant_dequant(x, axis=-1):
    """Quantize->dequantize x with MXFP8 per spec v1.1. Returns float array."""
    in_dtype = np.asarray(x).dtype
    x = np.asarray(x, dtype=np.float32)
    axis = axis % x.ndim
    k = x.shape[axis]
    pad = (-k) % 32
    xp = np.pad(x, [(0, pad) if i == axis else (0, 0) for i in range(x.ndim)])
    kk = xp.shape[axis]
    blocks = xp.reshape(xp.shape[:axis] + (kk // 32, 32) + xp.shape[axis + 1:])
    b_axis = axis + 1  # position of the block-internal 32-dim (NOT always -1!)
    m = np.abs(blocks).max(axis=b_axis, keepdims=True)
    with np.errstate(divide="ignore"):
        e = np.ceil(np.log2(m / np.float32(448.0)))
    e = np.where(m > 0, e, np.float32(0.0))
    S = np.clip(e + np.float32(127.0), 0.0, 254.0)
    scale = np.exp2(S - np.float32(127.0))
    q = e4m3_rint(blocks / scale)
    xq = (q * scale).astype(np.float32)
    xp2 = xq.reshape(xp.shape)
    sl = [slice(None)] * x.ndim
    sl[axis] = slice(0, k)
    return xp2[tuple(sl)].astype(in_dtype)


# ------------------------------------------------------- batched forward

_CHUNK = 512


def forward_batch(w, feats, *, w_quant=(), a_quant=(), nonlin_fp16=False,
                  layer_mask=None, trace=False, spec_axes=False):
    """feats: (N,98,40). Returns (logits, trace_dict).

    spec_axes=True quantizes stationary operands along the GEMM K axis
    per spec v1.1 §7.1 (weights: axis=0; attention V: axis=-2); the
    default False reproduces the phase-2 grouping (all operands axis=-1,
    measured to be NRMSE-equivalent for weights, audit_quant.py part B).

    When activation quantization is off, runs in float64 single shot (exact
    golden path). When on, runs chunked in float32 (speed; quantization noise
    dominates the f32/f64 gap by orders of magnitude).
    """
    feats = np.asarray(feats)
    if a_quant:
        dtype = np.float32
        outs = []
        tr = {}
        for i in range(0, feats.shape[0], _CHUNK):
            lg, tr_c = _forward_core(w, feats[i : i + _CHUNK].astype(dtype),
                                     w_quant=w_quant, a_quant=a_quant,
                                     nonlin_fp16=nonlin_fp16,
                                     layer_mask=layer_mask,
                                     trace=trace and i == 0,
                                     spec_axes=spec_axes)
            outs.append(lg)
            if trace and i == 0:
                tr = tr_c
        return np.concatenate(outs), tr
    return _forward_core(w, feats.astype(np.float64), w_quant=w_quant,
                         a_quant=a_quant, nonlin_fp16=nonlin_fp16,
                         layer_mask=layer_mask, trace=trace,
                         spec_axes=spec_axes)


def _forward_core(w, feats, *, w_quant, a_quant, nonlin_fp16,
                  layer_mask, trace, spec_axes=False):
    tr = {}
    wq = set(w_quant)
    aq = set(a_quant)
    lm = layer_mask

    def qw(name, arr, li=None):
        if name in wq and (lm is None or li in lm or name in ("patch", "head")):
            # weights are (K, N): spec v1.1 §7.1 blocks along K (axis 0)
            return mxfp8_quant_dequant(arr, axis=0 if spec_axes else -1)
        return arr

    def qa_k(name, arr, kax, li=None):
        """kax = the operand's GEMM K axis (used only when spec_axes)."""
        if name in aq and (lm is None or li in lm or name in ("patch", "head")):
            return mxfp8_quant_dequant(arr, axis=kax if spec_axes else -1)
        return arr

    def qa(name, arr, li=None):
        if name in aq and (lm is None or li in lm or name in ("patch", "head")):
            return mxfp8_quant_dequant(arr)
        return arr

    def f16(arr):
        return arr.astype(np.float16).astype(arr.dtype) if nonlin_fp16 else arr

    xin = qa("patch", feats)
    Wp = qw("patch", w["patch_kernel"])
    x = xin @ Wp + w["patch_bias"]
    x = np.concatenate([np.broadcast_to(w["class_emb"], (x.shape[0], 1, 64)), x], axis=1)
    x = x + w["pos_emb"]
    for i, lay in enumerate(w["layers"]):
        q_on = lm is None or i in lm
        xq = qa("qkv", x) if q_on else x
        q = xq @ (qw("qkv", lay["wq"]) if q_on else lay["wq"])
        k = xq @ (qw("qkv", lay["wk"]) if q_on else lay["wk"])
        v = xq @ (qw("qkv", lay["wv"]) if q_on else lay["wv"])
        qq = qa("qk", q) if q_on else q
        kk = qa("qk", k) if q_on else k
        scores = qq @ kk.transpose(0, 2, 1) / 8.0
        probs = f16(softmax(scores))
        pp = qa("av", probs) if q_on else probs
        vv = qa_k("av", v, -2) if q_on else v
        attn = pp @ vv
        ac = qa("comb", attn) if q_on else attn
        attn_out = ac @ (qw("comb", lay["wc"]) if q_on else lay["wc"]) + lay["bc"]
        x1 = f16(layernorm(x + attn_out, lay["g1"], lay["be1"]))
        xf = qa("ffn1", x1) if q_on else x1
        hidden = xf @ (qw("ffn1", lay["w1"]) if q_on else lay["w1"]) + lay["b1"]
        act = f16(gelu_exact(hidden))
        af = qa("ffn2", act) if q_on else act
        ffn_out = af @ (qw("ffn2", lay["w2"]) if q_on else lay["w2"]) + lay["b2"]
        x = f16(layernorm(x1 + ffn_out, lay["g2"], lay["be2"]))
        if trace:
            tr[f"layer{i:02d}_ln2_out"] = x.copy()
    co = qa("head", x[:, 0])
    logits = co @ qw("head", w["head_kernel"]) + w["head_bias"]
    return logits, tr


# ------------------------------------------------------------ experiment

_CFGS = {
    "E0": dict(w_quant=(), a_quant=(), nonlin_fp16=False),
    "E1": dict(w_quant=("patch", "qkv", "comb", "ffn1", "ffn2", "head"), a_quant=(),
               nonlin_fp16=False),
    "E2": dict(w_quant=("patch", "qkv", "comb", "ffn1", "ffn2", "head"),
               a_quant=("patch", "qkv", "qk", "av", "comb", "ffn1", "ffn2", "head"),
               nonlin_fp16=False),
    "E3": dict(w_quant=("patch", "qkv", "comb", "ffn1", "ffn2", "head"),
               a_quant=("patch", "qkv", "qk", "av", "comb", "ffn1", "ffn2", "head"),
               nonlin_fp16=True),
    # spec-aligned reruns (audit): stationary operands blocked along K axis
    "E1s": dict(w_quant=("patch", "qkv", "comb", "ffn1", "ffn2", "head"), a_quant=(),
                nonlin_fp16=False, spec_axes=True),
    "E2s": dict(w_quant=("patch", "qkv", "comb", "ffn1", "ffn2", "head"),
                a_quant=("patch", "qkv", "qk", "av", "comb", "ffn1", "ffn2", "head"),
                nonlin_fp16=False, spec_axes=True),
}


def _load_eval():
    feats = np.load(os.path.join(EVAL, "feats.npy")).astype(np.float64)
    labels = np.load(os.path.join(EVAL, "labels.npy"))
    return feats, labels


def _top1(logits, labels):
    return float((np.argmax(logits, axis=1) == labels).mean()) * 100.0


def _save(name, obj):
    with open(os.path.join(RESULTS, name + ".json"), "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=2, ensure_ascii=False)


def cmd_run(tag):
    cfg = dict(_CFGS[tag])
    w = load_kwt1()
    feats, labels = _load_eval()
    logits, _ = forward_batch(w, feats, **cfg)
    acc = _top1(logits, labels)
    n_ok = int((np.argmax(logits, axis=1) == labels).sum())
    print(f"[result] {tag}: Top-1 = {acc:.2f}% ({n_ok}/{len(labels)})")
    _save(tag, {"top1": acc, "n_ok": n_ok, "n": int(len(labels)),
                "cfg": {k: list(v) if isinstance(v, tuple) else v
                        for k, v in cfg.items()}})


def cmd_sens(n=1500, lo=0, hi=13, part=""):
    w = load_kwt1()
    feats, labels = _load_eval()
    stride = max(1, len(labels) // n)
    feats, labels = feats[::stride], labels[::stride]
    print(f"[info] sensitivity subset: {len(labels)} clips (stride {stride})")
    logits0, _ = forward_batch(w, feats, **_CFGS["E0"])
    acc0 = _top1(logits0, labels)
    print(f"[info] E0 baseline on subset: {acc0:.2f}%")
    res = {"E0_subset": acc0, "n": int(len(labels)), "layers": {}}
    ALLW = ("qkv", "qk", "av", "comb", "ffn1", "ffn2")
    for li in range(lo, min(hi, 12)):
        logits, _ = forward_batch(w, feats, w_quant=ALLW, a_quant=ALLW,
                                  layer_mask={li})
        acc = _top1(logits, labels)
        res["layers"][f"layer{li:02d}"] = acc
        print(f"  only layer{li:02d} quantized: {acc:.2f}%  (drop {acc0-acc:+.2f}pp)")
    if hi >= 12:
        for tag, mask in (("patch", "patch_only"), ("head", "head_only")):
            cfg = dict(w_quant=(tag,), a_quant=(tag,))
            logits, _ = forward_batch(w, feats, **cfg)
            acc = _top1(logits, labels)
            res["layers"][mask] = acc
            print(f"  only {mask} quantized: {acc:.2f}%  (drop {acc0-acc:+.2f}pp)")
    _save(f"sensitivity{part}", res)


def cmd_nrmse(n=256):
    w = load_kwt1()
    feats, labels = _load_eval()
    feats_s = feats[:n]
    _, tr0 = forward_batch(w, feats_s, trace=True, **_CFGS["E0"])
    _, tr2 = forward_batch(w, feats_s, trace=True, **_CFGS["E2"])
    print(f"[info] per-layer output NRMSE (E2 vs E0, {n} clips)")
    res = {}
    for i in range(12):
        key = f"layer{i:02d}_ln2_out"
        ref, tst = tr0[key].astype(np.float64), tr2[key].astype(np.float64)
        nrmse = float(np.sqrt(((tst - ref) ** 2).mean()) /
                      max(np.sqrt((ref ** 2).mean()), 1e-8))
        res[key] = nrmse
        print(f"  {key}: NRMSE = {nrmse*100:.2f}%")
    # undergrad-style: single FFN block (x1 -> ffn_out), both operands MXFP8,
    # input taken from the float model (isolates the FFN GEMMs' own noise)
    print("[info] single-FFN NRMSE (undergrad metric style, weights+acts MXFP8)")
    worst = 0.0
    for i, lay in enumerate(w["layers"]):
        x = feats_s @ w["patch_kernel"] + w["patch_bias"]
        x = np.concatenate([np.broadcast_to(w["class_emb"], (x.shape[0], 1, 64)), x], axis=1) + w["pos_emb"]
        for j in range(i):
            lj = w["layers"][j]
            q, k, v = x @ lj["wq"], x @ lj["wk"], x @ lj["wv"]
            probs = softmax(q @ k.transpose(0, 2, 1) / 8.0)
            ao = (probs @ v) @ lj["wc"] + lj["bc"]
            x1 = layernorm(x + ao, lj["g1"], lj["be1"])
            x = layernorm(x1 + gelu_exact(x1 @ lj["w1"] + lj["b1"]) @ lj["w2"] + lj["b2"],
                          lj["g2"], lj["be2"])
        qk, kk, vv = x @ lay["wq"], x @ lay["wk"], x @ lay["wv"]
        probs = softmax(qk @ kk.transpose(0, 2, 1) / 8.0)
        ao = (probs @ vv) @ lay["wc"] + lay["bc"]
        x1 = layernorm(x + ao, lay["g1"], lay["be1"])
        ref = gelu_exact(x1 @ lay["w1"] + lay["b1"]) @ lay["w2"] + lay["b2"]
        tst = gelu_exact(mxfp8_quant_dequant(x1) @ mxfp8_quant_dequant(lay["w1"]) + lay["b1"]) \
            @ mxfp8_quant_dequant(lay["w2"]) + lay["b2"]
        nrmse = float(np.sqrt(((tst - ref) ** 2).mean()) /
                      max(np.sqrt((ref ** 2).mean()), 1e-8))
        worst = max(worst, nrmse)
        res[f"ffn_layer{i:02d}"] = nrmse
        print(f"  ffn layer{i:02d}: NRMSE = {nrmse*100:.2f}%")
    res["ffn_worst"] = worst
    print(f"  worst FFN NRMSE = {worst*100:.2f}%  (undergrad threshold 3%)")
    _save("nrmse", res)


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "run":
        cmd_run(sys.argv[2])
    elif cmd == "sens":
        def _a(flag, default):
            return int(sys.argv[sys.argv.index(flag) + 1]) if flag in sys.argv else default
        cmd_sens(_a("--n", 1500), _a("--lo", 0), _a("--hi", 13),
                 part=f"_p{_a('--lo', 0)}")
    elif cmd == "nrmse":
        cmd_nrmse()
    else:
        raise SystemExit(f"unknown command: {cmd}")
