#!/usr/bin/env python3
"""Export real KWT-1 layer-0 attention inputs and golden tensors to a simple binary file."""
import json
import struct
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parents[1]
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))

from kwt_golden import load_kwt1  # noqa: E402


def main():
    weights = load_kwt1()["layers"][0]
    act_root = ARCHIVE / "golden" / "activations"
    tensors = [
        ("X", np.load(act_root / "sample00_down_layer00_in.npy")),
        ("Wq", weights["wq"]),
        ("Wk", weights["wk"]),
        ("Wv", weights["wv"]),
        ("golden_Q", np.load(act_root / "sample00_down_layer00_q.npy")),
        ("golden_K", np.load(act_root / "sample00_down_layer00_k.npy")),
        ("golden_V", np.load(act_root / "sample00_down_layer00_v.npy")),
        ("golden_S", np.load(act_root / "sample00_down_layer00_scores.npy")),
        ("golden_P", np.load(act_root / "sample00_down_layer00_probs.npy")),
    ]
    for name, tensor in tensors:
        if name in ("Wq", "Wk", "Wv"):
            assert tensor.shape == (64, 64), (name, tensor.shape)
        elif name in ("golden_S", "golden_P"):
            assert tensor.shape == (99, 99), (name, tensor.shape)
        else:
            assert tensor.shape == (99, 64), (name, tensor.shape)

    out_dir = ROOT / "data"
    out_dir.mkdir(parents=True, exist_ok=True)
    out_path = out_dir / "kwt1_layer0_attention.bin"
    with out_path.open("wb") as f:
        f.write(struct.pack("<4I", 0x4B575431, 1, 99, 64))
        f.write(struct.pack("<I", len(tensors)))
        for name, tensor in tensors:
            encoded = name.encode("ascii")
            assert len(encoded) < 32
            f.write(struct.pack("<32sII", encoded, tensor.shape[0], tensor.shape[1]))
            f.write(np.asarray(tensor, dtype="<f4").tobytes(order="C"))
    print(f"exported {len(tensors)} tensors to {out_path}")


if __name__ == "__main__":
    main()
