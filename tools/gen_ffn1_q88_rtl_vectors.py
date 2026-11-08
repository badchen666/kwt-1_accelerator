# coding=utf-8
"""Export real KWT-1 layer-0 FFN1 ACC65 and integer-Golden RTL vectors."""
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = ROOT / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))
sys.path.insert(0, str(ROOT / "vxe_design" / "model"))
sys.path.insert(0, str(ROOT / "vxe_design" / "tools"))
from kwt_bitexact import _f32, _gemm_f32, _q_act  # noqa: E402
from kwt_fx16_softmax import attention_fx16, gemm_acc65  # noqa: E402
from ffn_q88_gelu import (GELU_TABLE_PATH, _acc65_to_q88_numba, ffn1_q88,
                          quantize_q88_float)  # noqa: E402
from run_ffn_q88_network import KWTFFNQ88  # noqa: E402

OUT = ROOT / "vxe_design" / "sim" / "vectors" / "ffn1_q88"
SOURCE_X_PATH = ARCHIVE / "golden" / "activations" / "sample00_down_layer00_in.npy"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_mem(path, values, digits):
    mask = (1 << (digits * 4)) - 1
    with path.open("w", encoding="ascii", newline="\n") as stream:
        for value in values:
            stream.write(f"{int(value) & mask:0{digits}x}\n")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    model = KWTFFNQ88(bias_mode="post", collect_stats=False)
    layer = model.weights["layers"][0]
    weights = model.weights_mx.layers[0]
    x = np.load(SOURCE_X_PATH).astype(np.float64).reshape(1, 99, 64)
    qkv = _gemm_f32(x.reshape(99, 64), weights["wqkv"]).reshape(1, 99, 192)
    attention, _, _, _ = attention_fx16(qkv[0, :, :64], qkv[0, :, 64:128], qkv[0, :, 128:])
    ao = _gemm_f32(attention, weights["wc"]).reshape(1, 99, 64)
    x1_float = model._ln(x + ao + layer["bc"], 0)
    x1 = np.rint(x1_float.reshape(99, 64) * 256.0).astype(np.int16)
    w1 = weights["w1"]
    a_codes, a_scales = _q_act(x1.astype(np.float64) / 256.0)
    raw, nan, overflow = gemm_acc65(a_codes, a_scales, w1[0], w1[1])
    activated, codes, scales, stats = ffn1_q88(
        raw, nan, overflow, layer["b1"], bias_mode="post", collect_stats=True)
    hidden, errors = _acc65_to_q88_numba(raw, nan, overflow)
    bias = quantize_q88_float(layer["b1"])
    biased = hidden.astype(np.int32) + bias.astype(np.int32)
    if np.any(errors) or np.any(biased < -32768) or np.any(biased > 32767):
        raise FloatingPointError("real FFN1 Q8.8 conversion/bias overflow")
    hidden = biased.astype(np.int16)

    acc_tiles, hidden_tiles, gelu_vectors = [], [], []
    for group in range(25):
        for col_tile in range(64):
            acc_word = 0
            hidden_word = 0
            for lane in range(16):
                row = group * 4 + lane // 4
                col = col_tile * 4 + lane % 4
                raw_value = int(raw[row, col]) if row < 99 else 0
                hidden_value = int(hidden[row, col]) if row < 99 else 0
                acc_word |= (raw_value & ((1 << 65) - 1)) << (lane * 65)
                hidden_word |= (hidden_value & 0xFFFF) << (lane * 16)
            acc_tiles.append(acc_word)
            hidden_tiles.append(hidden_word)
        for pair in range(128):
            vector = 0
            for lane in range(8):
                row = group * 4 + lane // 2
                col = pair * 2 + lane % 2
                value = int(activated[row, col]) if row < 99 else 0
                vector |= (value & 0xFFFF) << (lane * 16)
            gelu_vectors.append(vector)

    entry_data, entry_scales = [], []
    for group in range(25):
        for block in range(8):
            data_word = 0
            scale_word = 0
            for row_in_group in range(4):
                row = group * 4 + row_in_group
                if row < 99:
                    row_codes = [int(value) for value in codes[row, block]]
                    row_scale = int(scales[row, block])
                else:
                    row_codes = [0x80] * 32
                    row_scale = 127
                for index, code in enumerate(row_codes):
                    data_word |= code << ((row_in_group * 32 + index) * 8)
                scale_word |= row_scale << (row_in_group * 8)
            entry_data.append(data_word)
            entry_scales.append(scale_word)

    write_mem(OUT / "ffn1_x1.mem", [int(value) for value in x1.ravel()], 4)
    write_mem(OUT / "ffn1_acc65.mem", acc_tiles, 260)
    write_mem(OUT / "ffn1_hidden.mem", hidden_tiles, 64)
    write_mem(OUT / "ffn1_bias.mem", [int(value) for value in bias], 4)
    write_mem(OUT / "ffn1_gelu.mem", gelu_vectors, 32)
    write_mem(OUT / "ffn1_entry_data.mem", entry_data, 256)
    write_mem(OUT / "ffn1_entry_scale.mem", entry_scales, 8)
    np.savez(OUT / "ffn1_real_golden.npz", x1=x1, raw=raw, hidden=hidden,
             activated=activated, codes=codes, scales=scales, bias=bias)
    hashes = {path.name: sha256(path) for path in sorted(OUT.glob("*.mem"))}
    metadata = {
        "status": "PASS", "contract": "FFN256-Q88-ACC65-BIASPOST-GELU512Q20-MXFP8-v1",
        "source": "real KWT-1 layer-0 LN1 output and W1/b1",
        "rows": 99, "columns": 256, "row_groups": 25, "acc_tiles": len(acc_tiles),
        "gelu_vectors": len(gelu_vectors), "mxfp8_entries": len(entry_data),
        "conversion_errors": stats["conversion_errors"],
        "input_range": [stats["input_min"], stats["input_max"]],
        "output_range": [stats["output_min"], stats["output_max"]],
        "max_abs_gelu_error_same_q88_input": stats["max_abs_gelu_error_same_q88_input"],
        "source_x_sha256": sha256(SOURCE_X_PATH), "table_sha256": sha256(GELU_TABLE_PATH),
        "entry_layout": "entry=row_group*8+block; four rows of 32 E4M3 plus four scales",
        "sha256": hashes,
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
