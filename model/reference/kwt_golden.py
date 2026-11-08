# coding=utf-8
"""Pure-numpy float64 golden re-implementation of KWT-1 forward pass.

Takes 98x40 MFCC features (produced by the repo's SpeechFeatures frontend,
which is offloaded to the host per the competition rules) and computes logits
from the extracted .npy weights. Serves three purposes:

  1. validation:   bit-close match vs. the TF model (logits + top-1)
  2. dump:         per-layer activation dumps + per-32-block dynamic-range stats
  3. phase-2 base: the MXFP8 quant experiments plug into this same forward pass

Usage:
  venv_kwt/Scripts/python kwt_golden.py validate [--n 100]
  venv_kwt/Scripts/python kwt_golden.py dump [--n 256] [--full 8]
"""
import json
import math
import os
import sys

import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
WEIGHTS = os.path.join(ROOT, "golden", "weights")
ACT_OUT = os.path.join(ROOT, "golden", "activations")

# ---------------------------------------------------------------- weights


def _manifest_weights():
    with open(os.path.join(WEIGHTS, "manifest.json"), encoding="utf-8") as f:
        man = json.load(f)
    w = {}
    for name, meta in man.items():
        if meta["file"] is None or ".OPTIMIZER_SLOT" in name or name.startswith("optimizer/"):
            continue
        w[name] = np.load(os.path.join(WEIGHTS, meta["file"]))
    return w


def load_kwt1():
    """Return a structured weight dict for the numpy forward pass."""
    w = _manifest_weights()
    P = "layer_with_weights-0/"
    out = {"layers": []}
    out["patch_kernel"] = w[P + "patch_proj/kernel/.ATTRIBUTES/VARIABLE_VALUE"]      # (40,64)
    out["patch_bias"] = w[P + "patch_proj/bias/.ATTRIBUTES/VARIABLE_VALUE"]          # (64,)
    out["pos_emb"] = w[P + "pos_emb/.ATTRIBUTES/VARIABLE_VALUE"][0]                  # (99,64)
    out["class_emb"] = w[P + "class_emb/.ATTRIBUTES/VARIABLE_VALUE"][0, 0]           # (64,)
    for i in range(12):
        lp = P + f"enc_layers/{i}/"
        lay = {
            "wq": w[lp + "att/query_dense/kernel/.ATTRIBUTES/VARIABLE_VALUE"],       # (64,64)
            "wk": w[lp + "att/key_dense/kernel/.ATTRIBUTES/VARIABLE_VALUE"],
            "wv": w[lp + "att/value_dense/kernel/.ATTRIBUTES/VARIABLE_VALUE"],
            "wc": w[lp + "att/combine_heads/kernel/.ATTRIBUTES/VARIABLE_VALUE"],
            "bc": w[lp + "att/combine_heads/bias/.ATTRIBUTES/VARIABLE_VALUE"],
            "w1": w[lp + "ffn/layer_with_weights-0/kernel/.ATTRIBUTES/VARIABLE_VALUE"],  # (64,256)
            "b1": w[lp + "ffn/layer_with_weights-0/bias/.ATTRIBUTES/VARIABLE_VALUE"],
            "w2": w[lp + "ffn/layer_with_weights-1/kernel/.ATTRIBUTES/VARIABLE_VALUE"],  # (256,64)
            "b2": w[lp + "ffn/layer_with_weights-1/bias/.ATTRIBUTES/VARIABLE_VALUE"],
            "g1": w[lp + "layernorm1/gamma/.ATTRIBUTES/VARIABLE_VALUE"],
            "be1": w[lp + "layernorm1/beta/.ATTRIBUTES/VARIABLE_VALUE"],
            "g2": w[lp + "layernorm2/gamma/.ATTRIBUTES/VARIABLE_VALUE"],
            "be2": w[lp + "layernorm2/beta/.ATTRIBUTES/VARIABLE_VALUE"],
        }
        out["layers"].append(lay)
    H = "layer_with_weights-1/layer_with_weights-0/"
    out["head_kernel"] = w[H + "kernel/.ATTRIBUTES/VARIABLE_VALUE"]                  # (64,12)
    out["head_bias"] = w[H + "bias/.ATTRIBUTES/VARIABLE_VALUE"]                      # (12,)
    return out


# ---------------------------------------------------------------- forward

_LN_EPS = 1e-6


def _erf_fast(x):
    """Abramowitz-Stegun 7.1.26 erf approximation, |err| <= 1.5e-7, vectorized."""
    a1, a2, a3, a4, a5, p = (0.254829592, -0.284496736, 1.421413741,
                             -1.453152027, 1.061405429, 0.3275911)
    sign = np.sign(x)
    ax = np.abs(x)
    t = 1.0 / (1.0 + p * ax)
    y = 1.0 - (((((a5 * t + a4) * t) + a3) * t + a2) * t + a1) * t * np.exp(-ax * ax)
    return sign * y


def gelu_exact(x):
    return 0.5 * x * (1.0 + _erf_fast(x / math.sqrt(2.0)))


def layernorm(x, g, b, eps=_LN_EPS):
    mu = x.mean(axis=-1, keepdims=True)
    var = x.var(axis=-1, keepdims=True)
    return (x - mu) / np.sqrt(var + eps) * g + b


def softmax(x):
    x = x - x.max(axis=-1, keepdims=True)
    e = np.exp(x)
    return e / e.sum(axis=-1, keepdims=True)


def forward(weights, feats98x40, trace=False):
    """feats98x40: (98,40) MFCC. Returns (logits(12,), trace_dict)."""
    tr = {}
    w = weights
    x = feats98x40 @ w["patch_kernel"] + w["patch_bias"]          # (98,64)
    tr["patch_proj_out"] = x
    x = np.concatenate([w["class_emb"][None, :], x], axis=0)      # (99,64)
    x = x + w["pos_emb"]
    tr["embed_in"] = x
    for i, lay in enumerate(w["layers"]):
        p = f"layer{i:02d}_"
        tr[p + "in"] = x
        q = x @ lay["wq"]
        k = x @ lay["wk"]
        v = x @ lay["wv"]
        scores = q @ k.T / 8.0                                    # sqrt(64)=8
        probs = softmax(scores)
        attn = probs @ v
        attn_out = attn @ lay["wc"] + lay["bc"]
        x1 = layernorm(x + attn_out, lay["g1"], lay["be1"])
        hidden = x1 @ lay["w1"] + lay["b1"]
        act = gelu_exact(hidden)
        ffn_out = act @ lay["w2"] + lay["b2"]
        x = layernorm(x1 + ffn_out, lay["g2"], lay["be2"])
        if trace:
            tr[p + "q"] = q
            tr[p + "k"] = k
            tr[p + "v"] = v
            tr[p + "scores"] = scores
            tr[p + "probs"] = probs
            tr[p + "attn_out"] = attn_out
            tr[p + "ln1_out"] = x1
            tr[p + "ffn_preact"] = hidden
            tr[p + "ffn_out"] = ffn_out
            tr[p + "ln2_out"] = x
    class_out = x[0]
    logits = class_out @ w["head_kernel"] + w["head_bias"]
    tr["class_output"] = class_out
    tr["logits"] = logits
    return logits, tr


# ------------------------------------------------------- frontend + eval


def _tf_frontend():
    """Build TF model once; return (mfcc_fn, tf_logits_fn, labels)."""
    from run_kwt1 import build_flags, kws_transformer, KWT1  # sets legacy-keras env + shims, imports TF
    import tensorflow as tf  # noqa: F401

    flags = build_flags()
    flags.batch_size = 32
    model = kws_transformer.model(flags)
    model.load_weights(os.path.join(KWT1, "best_weights")).expect_partial()
    feat_model = tf.keras.Model(model.input, model.get_layer("speech_features").output)
    labels = open(os.path.join(KWT1, "labels.txt"), encoding="utf-8").read().split()

    def mfcc_fn(audio_batch):
        return feat_model(audio_batch, training=False).numpy()

    def logits_fn(audio_batch):
        out = model(audio_batch, training=False)
        return (out[0] if isinstance(out, (list, tuple)) else out).numpy()

    return mfcc_fn, logits_fn, labels


def _collect_clips(n_per_label):
    from run_kwt1 import read_wav_16k

    base = os.path.join(ROOT, "mini_speech_commands")
    clips = []
    for lab in sorted(os.listdir(base)):
        d = os.path.join(base, lab)
        if not os.path.isdir(d):
            continue
        wavs = sorted(f for f in os.listdir(d) if f.endswith(".wav"))[:n_per_label]
        clips += [(os.path.join(d, f), lab) for f in wavs]
    return clips, read_wav_16k


def _batched(xs, bs):
    for i in range(0, len(xs), bs):
        yield xs[i : i + bs]


def cmd_validate(n_per_label=13):
    weights = load_kwt1()
    mfcc_fn, logits_fn, labels = _tf_frontend()
    clips, reader = _collect_clips(n_per_label)
    print(f"[info] validating on {len(clips)} clips ({n_per_label}/label)")
    max_abs = 0.0
    n_agree = n_tot = 0
    bs = 32
    for chunk in _batched(clips, bs):
        audio = np.stack([reader(p) for p, _ in chunk])
        feats = mfcc_fn(audio)                                    # (b,98,40)
        tf_logits = logits_fn(audio)                              # (b,12)
        for j, (path, _lab) in enumerate(chunk):
            np_logits, _ = forward(weights, feats[j].astype(np.float64))
            d = float(np.max(np.abs(np_logits - tf_logits[j].astype(np.float64))))
            max_abs = max(max_abs, d)
            n_agree += int(np.argmax(np_logits) == np.argmax(tf_logits[j]))
            n_tot += 1
    print(f"[result] clips={n_tot}  max|dlogits|={max_abs:.3e}  top1-agree={n_agree}/{n_tot}")
    ok = (max_abs < 1e-3) and (n_agree == n_tot)
    print(f"[verdict] {'PASS' if ok else 'FAIL'} (threshold: max|dlogits|<1e-3 and 100% top1 agreement)")


# ------------------------------------------------------------- dump/stats

# tensors that feed GEMMs (MXFP8 operand candidates) -> dynamic-range focus
GEMM_INPUT_TENSORS = [
    ("in", "QKV 投影输入 x"),
    ("q", "Q"), ("k", "K"), ("v", "V"),
    ("probs", "Softmax 概率 P"),
    ("attn_out", "注意力输出(AV 后)"),
    ("ln1_out", "FFN1 输入(LN1 后)"),
    ("ffn_preact", "FFN 隐层(GELU 前)"),
    ("ffn_out", "FFN2 输入=GELU 后"),  # note: ffn2 input is post-GELU act
]


def _block_stats(arr):
    """Per-32-block maxabs stats along the last (K) axis."""
    a = np.asarray(arr, dtype=np.float64)
    k = a.shape[-1]
    pad = (-k) % 32
    if pad:
        a = np.concatenate([a, np.zeros(a.shape[:-1] + (pad,))], axis=-1)
    blocks = a.reshape(a.shape[:-1] + (-1, 32))
    bmax = np.abs(blocks).max(axis=-1).ravel()
    nz = bmax[bmax > 0]
    out = {
        "shape": list(arr.shape),
        "global_absmax": float(np.abs(a).max()),
        "mean_abs": float(np.abs(a).mean()),
        "block_maxabs_p50": float(np.percentile(nz, 50)),
        "block_maxabs_p99": float(np.percentile(nz, 99)),
        "block_maxabs_max": float(bmax.max()),
    }
    # ratio of block maxabs to block mean-abs: outlier severity inside blocks
    bmean = np.abs(blocks).mean(axis=-1).ravel()
    ratio = bmax / np.maximum(bmean, 1e-30)
    out["block_outlier_ratio_p99"] = float(np.percentile(ratio, 99))
    return out


def cmd_dump(n_per_label=32, n_full=8):
    os.makedirs(ACT_OUT, exist_ok=True)
    weights = load_kwt1()
    mfcc_fn, _, labels = _tf_frontend()
    clips, reader = _collect_clips(n_per_label)
    print(f"[info] dumping activations for {len(clips)} clips")
    stats = {}
    saved = 0
    bs = 32
    for chunk in _batched(clips, bs):
        audio = np.stack([reader(p) for p, _ in chunk])
        feats = mfcc_fn(audio)
        for j, (path, lab) in enumerate(chunk):
            _, tr = forward(weights, feats[j].astype(np.float64), trace=True)
            for name, arr in tr.items():
                s = _block_stats(arr)
                acc = stats.setdefault(name, [])
                acc.append(s)
            if saved < n_full:
                for name, arr in tr.items():
                    np.save(os.path.join(ACT_OUT, f"sample{saved:02d}_{lab}_{name}.npy"), arr)
                saved += 1
    # aggregate
    agg = {}
    for name, lst in stats.items():
        agg[name] = {
            "n_samples": len(lst),
            "shape": lst[0]["shape"],
            "global_absmax": max(s["global_absmax"] for s in lst),
            "mean_abs_avg": sum(s["mean_abs"] for s in lst) / len(lst),
            "block_maxabs_p99_worst": max(s["block_maxabs_p99"] for s in lst),
            "block_outlier_ratio_p99_worst": max(s["block_outlier_ratio_p99"] for s in lst),
        }
    with open(os.path.join(ACT_OUT, "stats.json"), "w", encoding="utf-8") as f:
        json.dump(agg, f, indent=2, ensure_ascii=False)
    print(f"[info] stats written to {os.path.join(ACT_OUT, 'stats.json')}")
    print(f"[info] full activation dumps for {saved} clips in {ACT_OUT}")
    # print compact table for GEMM-relevant tensors
    print(f"\n{'tensor':<28s} {'absmax':>10s} {'mean|x|':>10s} {'blk_p99':>10s} {'outlier_p99':>12s}")
    for name in sorted(agg):
        a = agg[name]
        print(f"{name:<28s} {a['global_absmax']:>10.3f} {a['mean_abs_avg']:>10.4f} "
              f"{a['block_maxabs_p99_worst']:>10.3f} {a['block_outlier_ratio_p99_worst']:>12.1f}")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "validate"

    def _arg(flag, default):
        return int(sys.argv[sys.argv.index(flag) + 1]) if flag in sys.argv else default

    if cmd == "validate":
        cmd_validate(_arg("--n", 13))
    elif cmd == "dump":
        cmd_dump(_arg("--n", 32), _arg("--full", 8))
    else:
        raise SystemExit(f"unknown command: {cmd}")
