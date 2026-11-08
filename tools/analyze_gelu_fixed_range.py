# coding=utf-8
"""Inspect dynamic range of the captured RTL FFN1+bias and reference GELU tensors."""
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
RESULT = ROOT / "results" / "encoder_full"

for stem in ("bias", "gelu"):
    chunks = []
    for chunk, rows in enumerate((32, 32, 32, 3)):
        path = RESULT / f"ffn1_c{chunk}_{stem}_fp32.bin"
        values = np.fromfile(path, dtype="<f4").reshape(rows, 256)
        chunks.append(values)
    matrix = np.concatenate(chunks, axis=0)
    print(
        f"{stem}: shape={matrix.shape} min={matrix.min():.9f} max={matrix.max():.9f} "
        f"mean_abs={np.mean(np.abs(matrix)):.9f}"
    )
    for integer_bits in (8, 7, 6, 5, 4):
        limit = 2 ** (integer_bits - 1)
        outside = int(np.count_nonzero((matrix < -limit) | (matrix >= limit)))
        print(f"  S16.F{16-integer_bits}: range=[{-limit},{limit}) outside={outside}")
    for percentile in (99.0, 99.9, 99.99, 100.0):
        print(f"  abs_p{percentile}={np.percentile(np.abs(matrix), percentile):.9f}")
