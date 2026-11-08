import json
import math
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "vxe_design" / "results" / "ln_fx16_contract_sanity.json"
EPSILON = 67
MIN_VARIANCE = 16385


def rne(value, shift):
    if shift == 0:
        return int(value)
    sign = -1 if value < 0 else 1
    quotient, remainder = divmod(abs(int(value)), 1 << shift)
    quotient += 2 * remainder > (1 << shift) or (2 * remainder == (1 << shift) and (quotient & 1))
    return sign * quotient


def rsqrt_code(variance):
    dividend, remainder = divmod(1 << 46, variance)
    root = math.isqrt(dividend)
    square_remainder = dividend - root * root
    up = square_remainder > root
    if square_remainder == root:
        up = 4 * remainder > variance or (4 * remainder == variance and (root & 1))
    return root + up


def row_fx16(x, gamma, beta):
    x_codes = np.rint(np.asarray(x, dtype=np.float64) * 2048).astype(np.int64)
    g_codes = np.rint(np.asarray(gamma, dtype=np.float64) * 8192).astype(np.int64)
    b_codes = np.rint(np.asarray(beta, dtype=np.float64) * 8192).astype(np.int64)
    if np.any(x_codes < -32768) or np.any(x_codes > 32767):
        return "input_range", None
    if np.any(g_codes < -32768) or np.any(g_codes > 32767) or np.any(b_codes < -32768) or np.any(b_codes > 32767):
        return "parameter_range", None
    total = int(x_codes.sum())
    assert -(1 << 21) <= total < (1 << 21)
    mean = rne(total, 6)
    centered = x_codes - mean
    assert np.all(centered >= -(1 << 16)) and np.all(centered < (1 << 16))
    square_sum = int(np.square(centered.astype(object)).sum())
    assert 0 <= square_sum < (1 << 38)
    variance = rne(square_sum << 4, 6) + EPSILON
    assert 0 < variance < (1 << 36)
    constant = bool(np.all(centered == 0))
    reciprocal = 0 if constant else rsqrt_code(variance)
    if not constant and not 0 < reciprocal < (1 << 16):
        return "rsqrt_range", None
    y_codes = []
    max_normalized = 0
    for c, g, b in zip(centered, g_codes, b_codes):
        product = int(c) * reciprocal
        assert -(1 << 32) <= product < (1 << 32)
        normalized = rne(product, 9)
        max_normalized = max(max_normalized, abs(normalized))
        if not -(1 << 15) <= normalized < (1 << 15):
            return "normalized_range", None
        affine = normalized * int(g) + (int(b) << 12)
        assert -(1 << 32) <= affine < (1 << 32)
        y = rne(affine, 14)
        if not -(1 << 15) <= y < (1 << 15):
            return "output_range", None
        y_codes.append(y)
    return "ok", {
        "x": x_codes,
        "mean": mean,
        "centered": centered,
        "square_sum": square_sum,
        "variance": variance,
        "reciprocal": reciprocal,
        "constant": constant,
        "y": np.asarray(y_codes, dtype=np.int64),
        "max_normalized_code": max_normalized,
    }


rng = np.random.default_rng(20261106)
rows = []
for _ in range(10000):
    mean = rng.uniform(-2.0, 2.0)
    sigma = math.exp(rng.uniform(math.log(0.20), math.log(5.0)))
    x = np.clip(mean + sigma * rng.standard_normal(64), -15.9, 15.9).astype(np.float32)
    gamma = rng.uniform(0.75, 1.50, 64).astype(np.float32)
    beta = rng.uniform(-0.25, 0.30, 64).astype(np.float32)
    rows.append((x, gamma, beta, "random_realistic"))
for value in (-16.0, -1.0, 0.0, 1.0, 32767 / 2048):
    rows.append((np.full(64, value, dtype=np.float32), np.ones(64, dtype=np.float32), np.linspace(-0.2, 0.25, 64).astype(np.float32), "constant"))
for scale in (1 / 2048, 2 / 2048, 4 / 2048, 16 / 2048, 0.25):
    x = (np.linspace(-1, 1, 64) * scale).astype(np.float32)
    rows.append((x, np.ones(64, dtype=np.float32), np.zeros(64, dtype=np.float32), "near_constant_or_small"))

stats = {}
errors = []
max_abs = 0.0
max_row_l1 = 0.0
max_normalized_code = 0
for x, gamma, beta, category in rows:
    status, trace = row_fx16(x, gamma, beta)
    stats[category] = stats.get(category, 0) + 1
    if status != "ok":
        errors.append({"category": category, "status": status})
        continue
    reference = (x.astype(np.float64) - x.astype(np.float64).mean()) / np.sqrt(x.astype(np.float64).var() + 1e-6) * gamma.astype(np.float64) + beta.astype(np.float64)
    result = trace["y"].astype(np.float64) / 2048
    error = np.abs(result - reference)
    max_abs = max(max_abs, float(error.max()))
    max_row_l1 = max(max_row_l1, float(error.sum()))
    max_normalized_code = max(max_normalized_code, trace["max_normalized_code"])

result = {
    "status": "integer_contract_sanity_only",
    "contract": "LN64-FX16-S11-G13-R10-v1",
    "rows_tested": len(rows),
    "categories": stats,
    "successful_rows": len(rows) - len(errors),
    "rejected_rows": errors,
    "max_abs_vs_fp64_original_inputs": max_abs,
    "max_row_l1_vs_fp64_original_inputs": max_row_l1,
    "max_normalized_code": max_normalized_code,
    "normalized_s16f12_limit": 32767,
    "epsilon_code_f26": EPSILON,
    "minimum_nonconstant_variance_code_f26": MIN_VARIANCE,
    "not_proven": "No full training/validation run and no RTL verification; these are arithmetic sanity checks only.",
}
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(json.dumps(result, ensure_ascii=False, indent=2))
