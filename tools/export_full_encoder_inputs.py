#!/usr/bin/env python3
"""Export real KWT-1 layer-0 tensors for the complete RTL Encoder regression."""
import struct
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))
from kwt_golden import load_kwt1  # noqa: E402


def q88_parameter(values):
    codes = np.rint(np.asarray(values, dtype=np.float64) * 256.0).astype(np.int16)
    return codes.astype(np.float32) / 256.0


def main():
    layer = load_kwt1()["layers"][0]
    x = np.load(ARCHIVE / "golden" / "activations" / "sample00_down_layer00_in.npy")
    tensors = [
        ("X", x), ("Wq", layer["wq"]), ("Wk", layer["wk"]),
        ("Wv", layer["wv"]), ("Wc", layer["wc"]),
        ("bc", np.asarray(layer["bc"], dtype=np.float32).reshape(1, 64)),
        ("g1_q88", q88_parameter(layer["g1"]).reshape(1, 64)),
        ("be1_q88", q88_parameter(layer["be1"]).reshape(1, 64)),
        ("W1", layer["w1"]), ("b1", np.asarray(layer["b1"], dtype=np.float32).reshape(1, 256)),
        ("W2", layer["w2"]), ("b2", np.asarray(layer["b2"], dtype=np.float32).reshape(1, 64)),
        ("b2_q88", q88_parameter(layer["b2"]).reshape(1, 64)),
        ("g2_q88", q88_parameter(layer["g2"]).reshape(1, 64)),
        ("be2_q88", q88_parameter(layer["be2"]).reshape(1, 64)),
    ]
    expected = {"X": (99, 64), "Wq": (64, 64), "Wk": (64, 64), "Wv": (64, 64),
                "Wc": (64, 64), "bc": (1, 64), "g1_q88": (1, 64), "be1_q88": (1, 64),
                "W1": (64, 256), "b1": (1, 256), "W2": (256, 64), "b2": (1, 64),
                "b2_q88": (1, 64), "g2_q88": (1, 64), "be2_q88": (1, 64)}
    out_dir = ROOT / "data"
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / "kwt1_layer0_full.bin"
    with path.open("wb") as stream:
        stream.write(struct.pack("<4I", 0x4B575431, 1, 99, 64))
        stream.write(struct.pack("<I", len(tensors)))
        for name, tensor in tensors:
            assert tensor.shape == expected[name], (name, tensor.shape)
            stream.write(struct.pack("<32sII", name.encode("ascii"), *tensor.shape))
            stream.write(np.asarray(tensor, dtype="<f4").tobytes(order="C"))
    print(f"FULL_ENCODER_INPUT_EXPORT_PASS tensors={len(tensors)} path={path}")


if __name__ == "__main__":
    main()
