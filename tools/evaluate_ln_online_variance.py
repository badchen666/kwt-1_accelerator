# coding=utf-8
"""Prove/evaluate exact online-sum-of-squares LayerNorm variance fusion.

The candidate is NOT E(X^2)-M^2. Because M is the RNE-rounded mean, the exact
identity is sum((X-M)^2) = sum(X^2) - 2*M*sum(X) + 64*M^2.
All checks use Python arbitrary-precision integers and the frozen RNE helper.
"""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "model"))
from ln_fx16 import rne_ref  # noqa: E402


def unpack_rtl_x():
    lines = (ROOT / "vectors" / "ln_x.mem").read_text(encoding="ascii").splitlines()
    rows = []
    for group in range(len(lines) // 32):
        values = np.zeros((4, 64), dtype=np.int64)
        for pair in range(32):
            packed = int(lines[group * 32 + pair], 16)
            for row in range(4):
                for lane in range(2):
                    code = (packed >> (row * 32 + lane * 16)) & 0xFFFF
                    values[row, pair * 2 + lane] = code - 65536 if code & 32768 else code
        rows.extend(values)
    return np.stack(rows)


def evaluate(rows):
    mismatches = 0
    constant_mismatches = 0
    variance_mismatches = 0
    naive_mismatches = 0
    max_naive_error = 0
    max_corrected = 0
    max_abs_middle = 0
    examples = []
    for row in rows:
        x = np.asarray(row, dtype=np.int64)
        total = int(x.sum())
        square_total = sum(int(value) * int(value) for value in x)
        mean = rne_ref(total, 6)
        centered_sum = sum((int(value) - mean) ** 2 for value in x)
        corrected = square_total - 2 * mean * total + 64 * mean * mean
        naive = square_total - 64 * mean * mean
        mismatch = corrected != centered_sum
        mismatches += int(mismatch)
        if mismatch and len(examples) < 5:
            examples.append({"x": x.tolist(), "mean": mean, "expected": centered_sum,
                             "corrected": corrected})
        constant_mismatches += int((corrected == 0) != bool(np.all(x == mean)))
        variance_mismatches += int(rne_ref(corrected << 4, 6) != rne_ref(centered_sum << 4, 6))
        naive_mismatches += int(naive != centered_sum)
        max_naive_error = max(max_naive_error, abs(naive - centered_sum))
        max_corrected = max(max_corrected, corrected)
        max_abs_middle = max(max_abs_middle, abs(square_total - 2 * mean * total),
                             abs(64 * mean * mean))
    return {
        "rows": len(rows), "corrected_sum_mismatches": mismatches,
        "rounded_variance_mismatches": variance_mismatches,
        "constant_detection_mismatches": constant_mismatches,
        "naive_E_X2_minus_M2_mismatch_rows": naive_mismatches,
        "naive_max_absolute_sum_error": max_naive_error,
        "max_corrected_sum": max_corrected,
        "corrected_sum_below_2^38": max_corrected < (1 << 38),
        "max_abs_intermediate": max_abs_middle,
        "signed_40bit_intermediate_sufficient": max_abs_middle < (1 << 39),
        "examples": examples,
    }


def main():
    rng = np.random.default_rng(20261106)
    directed = [
        np.full(64, value, dtype=np.int64) for value in (-32768, -2048, 0, 2048, 32767)
    ]
    for value in (-32768, -1024, 0, 1024, 32767):
        for delta in (-32, -1, 1, 31, 32, 96):
            row = np.full(64, value, dtype=np.int64)
            row[0] = np.clip(value + delta, -32768, 32767)
            directed.append(row)
    alternating = np.full(64, -32768, dtype=np.int64)
    alternating[1::2] = 32767
    directed.append(alternating)
    random_rows = [rng.integers(-32768, 32768, 64, dtype=np.int64) for _ in range(20000)]
    near_constant = []
    for _ in range(1000):
        row = np.full(64, rng.integers(-32768, 32768), dtype=np.int64)
        row[rng.integers(0, 64)] += rng.integers(-64, 65)
        near_constant.append(np.clip(row, -32768, 32767))
    rtl_rows = list(unpack_rtl_x())
    suites = {
        "directed": evaluate(directed),
        "random_full_range": evaluate(random_rows),
        "near_constant": evaluate(near_constant),
        "existing_rtl_vectors_including_real_kwt": evaluate(rtl_rows),
    }
    total_mismatches = sum(suite["corrected_sum_mismatches"] for suite in suites.values())
    total_variance_mismatches = sum(suite["rounded_variance_mismatches"] for suite in suites.values())
    result = {
        "status": "PASS" if total_mismatches == 0 and total_variance_mismatches == 0 else "FAIL",
        "identity": "SUMSQ = SUM_X2 - 2*M*SUM_X + 64*M^2",
        "mean": "M = RNE_S(SUM_X,6), exactly the frozen rounded mean",
        "variance": "V = RNE_U(SUMSQ<<4,6)+67, unchanged",
        "suites": suites,
        "total_rows": sum(suite["rows"] for suite in suites.values()),
        "recommendation": "Fuse online SUM_X2 and replace PASS1 with a serialized exact correction stage; do not use naive E(X2)-M^2",
    }
    output = ROOT / "results" / "ln_online_variance_equivalence.json"
    output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in result.items() if key != "suites"}, ensure_ascii=False, indent=2))
    for name, suite in suites.items():
        print(name, json.dumps({key: value for key, value in suite.items() if key != "examples"}))
    if result["status"] != "PASS":
        raise AssertionError("online variance identity mismatch")


if __name__ == "__main__":
    main()
