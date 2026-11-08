#!/usr/bin/env python3
"""Export independent real KWT-1 inputs for the E1 PV->A->Wc->R1 regression."""
import struct
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))
from kwt_golden import load_kwt1  # noqa: E402


def main():
    layer = load_kwt1()["layers"][0]
    x = np.load(ARCHIVE / "golden" / "activations" / "sample00_down_layer00_in.npy")
    tensors = [("X", x), ("Wq", layer["wq"]), ("Wk", layer["wk"]),
               ("Wv", layer["wv"]), ("Wc", layer["wc"]),
               ("bc", np.asarray(layer["bc"], dtype=np.float32).reshape(1, 64))]
    expected = {"X": (99, 64), "Wq": (64, 64), "Wk": (64, 64),
                "Wv": (64, 64), "Wc": (64, 64), "bc": (1, 64)}
    out_dir = ROOT / "data"
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / "kwt1_layer0_e1.bin"
    with path.open("wb") as stream:
        stream.write(struct.pack("<4I", 0x4B575431, 1, 99, 64))
        stream.write(struct.pack("<I", len(tensors)))
        for name, tensor in tensors:
            assert tensor.shape == expected[name], (name, tensor.shape)
            stream.write(struct.pack("<32sII", name.encode("ascii"), *tensor.shape))
            stream.write(np.asarray(tensor, dtype="<f4").tobytes(order="C"))
    print(f"E1_INPUT_EXPORT_PASS tensors={len(tensors)} path={path}")


if __name__ == "__main__":
    main()
