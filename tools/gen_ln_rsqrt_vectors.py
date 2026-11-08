# coding=utf-8
"""Directed/random exact vectors for the standalone RTL reciprocal square root."""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "model"))
from ln_fx16 import rsqrt_ref  # noqa: E402

rng = np.random.default_rng(20261106)
variances = [1, 2, 67, 16384, 16385, 16386, 1 << 20, 1 << 26, (1 << 36) - 1]
variances += rng.integers(16385, 1 << 30, 4096).tolist()
path = ROOT / "vectors" / "ln_rsqrt_cases.mem"
with path.open("w", encoding="ascii") as file:
    for variance in variances:
        supported = variance >= 16385
        reciprocal = rsqrt_ref(variance) if supported else 0
        range_error = int(not supported or not 0 < reciprocal <= 65535)
        # 36-bit V | 16-bit expected R | expected range_error.
        value = ((variance & ((1 << 36) - 1)) << 17) | ((reciprocal & 0xFFFF) << 1) | range_error
        file.write(f"{value:014x}\n")
summary = {"cases": len(variances), "range_error_cases": sum(v < 16385 for v in variances),
           "valid_cases": sum(v >= 16385 for v in variances), "vector": str(path)}
(ROOT / "vectors" / "rsqrt_manifest.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
print(json.dumps(summary, indent=2))
