#!/usr/bin/env python3
"""Compare RTL-chained layer inputs with the accepted full-network reference."""
from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "model"))
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "tools"))
from kwt_bitexact import EVAL, WeightsMX, _gemm_f32  # noqa: E402
from kwt_fx16_softmax import attention_fx16  # noqa: E402
from softmax_fx16 import softmax_row  # noqa: E402
from run_ffn_q88_network import KWTFFNQ88  # noqa: E402


def rtl_x(layer):
    path = ROOT / "sim" / "results" / "kwt1_12layer" / f"layer{layer:02d}" / "direct" / "ln2_y_q88.hex"
    words = np.array([int(x, 16) for x in path.read_text().split()], dtype=np.uint16)
    return words.view(np.int16).reshape(100, 64)[:99].astype(np.float64) / 256.0


def main():
    model = KWTFFNQ88(bias_mode="post")
    feats = np.load(Path(EVAL) / "feats.npy")[:1]
    w, wmx = model.weights, model.weights_mx
    x = _gemm_f32(feats.reshape(98, 40), wmx.patch).reshape(1, 98, 64)
    x = x + w["patch_bias"]
    cls = np.broadcast_to(w["class_emb"], (1, 1, 64))
    x = np.concatenate([cls, x], axis=1) + w["pos_emb"]
    for index in range(2):
        layer = w["layers"][index]
        weights = wmx.layers[index]
        qkv = _gemm_f32(x.reshape(99, 64), weights["wqkv"]).reshape(99, 192)
        if index == 1:
            previous_rtl = rtl_x(0)[None, :, :]
            difference = np.abs(previous_rtl - x)
            print("LAYER1_INPUT_DIFF", "max", difference.max(), "mean", difference.mean(),
                  "mismatches", np.count_nonzero(previous_rtl != x))
            qkv_rtl = _gemm_f32(previous_rtl.reshape(99, 64), weights["wqkv"]).reshape(99, 192)
            _, fx_ref, _, _ = attention_fx16(qkv[:, :64], qkv[:, 64:128], qkv[:, 128:])
            _, fx_rtl, _, _ = attention_fx16(qkv_rtl[:, :64], qkv_rtl[:, 64:128], qkv_rtl[:, 128:])
            print("LAYER1_QK_FX", "ref_range", [int(fx_ref.min()), int(fx_ref.max())],
                  "rtl_chain_range", [int(fx_rtl.min()), int(fx_rtl.max())],
                  "mismatches", np.count_nonzero(fx_ref != fx_rtl))
            underflows = []
            for row in range(99):
                result = softmax_row(fx_rtl[row].astype(np.int64).tolist())
                for col, (exp_value, probability) in enumerate(zip(result["exp"], result["probabilities"])):
                    if exp_value != 0 and probability == 0:
                        underflows.append((row, col, exp_value, result["denominator"], result["reciprocal"]))
            print("LAYER1_NORMALIZE_ZERO_UNDERFLOWS", "count", len(underflows),
                  "first", underflows[:5])
        attn, fx, _, _ = attention_fx16(qkv[:, :64], qkv[:, 64:128], qkv[:, 128:])
        print("LAYER", index, "QK_FX_RANGE", int(fx.min()), int(fx.max()))
        ao = _gemm_f32(attn, weights["wc"]).reshape(1, 99, 64)
        x1 = model._ln(x + ao + layer["bc"], index * 2)
        ffn = model._ffn(x1, layer, weights)
        x = model._ln(x1 + ffn + layer["b2"], index * 2 + 1)


if __name__ == "__main__":
    main()
