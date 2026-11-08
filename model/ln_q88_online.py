# coding=utf-8
"""Integer golden for LN64-Q88-ONLINE-D64-4CTX-v2.

The scalar path uses Python arbitrary-precision integers. The Numba path uses
only signed int64 arithmetic; all intermediate ranges are checked explicitly.
"""
import math
from pathlib import Path

import numba as nb
import numpy as np

CONTRACT = "LN64-Q88-ONLINE-D64-4CTX-v2"
WIDTH = 64
EPSILON_CODE = 268
MAX_RSQRT_CODE = (1 << 18) - 1

OK = 0
PROTOCOL = 1
INPUT_RANGE = 2
NORMALIZED_RANGE = 3
OUTPUT_RANGE = 4
RSQRT_RANGE = 5
INTERNAL = 6
ERROR_NAMES = {
    OK: "OK", PROTOCOL: "PROTOCOL", INPUT_RANGE: "INPUT_RANGE",
    NORMALIZED_RANGE: "NORMALIZED_RANGE", OUTPUT_RANGE: "OUTPUT_RANGE",
    RSQRT_RANGE: "RSQRT_RANGE", INTERNAL: "INTERNAL",
}


def rne_ref(value, shift):
    value = int(value)
    if shift == 0:
        return value
    sign = -1 if value < 0 else 1
    quotient, remainder = divmod(abs(value), 1 << shift)
    if 2 * remainder > (1 << shift) or (
            2 * remainder == (1 << shift) and (quotient & 1)):
        quotient += 1
    return sign * quotient


def rsqrt_ref(variance):
    """RNE(sqrt(2^50/V)), including exact rational halfway handling."""
    variance = int(variance)
    dividend, remainder = divmod(1 << 50, variance)
    root = math.isqrt(dividend)
    square_remainder = dividend - root * root
    up = square_remainder > root
    if square_remainder == root:
        up = (4 * remainder > variance or
              (4 * remainder == variance and (root & 1)))
    return root + int(up)


def quantize_codes(values, fraction_bits=8, signed_bits=16):
    array = np.asarray(values, dtype=np.float64)
    codes = np.rint(array * float(1 << fraction_bits)).astype(np.int64)
    lower = -(1 << (signed_bits - 1))
    upper = (1 << (signed_bits - 1)) - 1
    if np.any(codes < lower) or np.any(codes > upper):
        raise ValueError(f"INPUT_RANGE: S{signed_bits}.F{fraction_bits}")
    return codes.astype(np.int16)


def _empty_row_trace(error=OK):
    return {
        "error": int(error), "y": np.zeros(WIDTH, dtype=np.int16),
        "sum": 0, "sumsq": 0, "d": 0, "v": 0, "reciprocal": 0,
        "constant": False,
    }


def ln_row_ref(x_codes, gamma_codes, beta_codes):
    x = np.asarray(x_codes, dtype=np.int64)
    gamma = np.asarray(gamma_codes, dtype=np.int64)
    beta = np.asarray(beta_codes, dtype=np.int64)
    if x.shape != (WIDTH,) or gamma.shape != (WIDTH,) or beta.shape != (WIDTH,):
        return _empty_row_trace(PROTOCOL)
    if (np.any(x < -32768) or np.any(x > 32767) or
            np.any(gamma < -32768) or np.any(gamma > 32767) or
            np.any(beta < -32768) or np.any(beta > 32767)):
        return _empty_row_trace(INPUT_RANGE)

    total = int(x.sum())
    square_total = sum(int(value) * int(value) for value in x)
    if not -(1 << 21) <= total < (1 << 21):
        return _empty_row_trace(INTERNAL)
    if not 0 <= square_total < (1 << 37):
        return _empty_row_trace(INTERNAL)
    square_of_sum = total * total
    shifted_square_total = square_total << 6
    middle = shifted_square_total - square_of_sum
    if not -(1 << 44) <= middle < (1 << 44):
        return _empty_row_trace(INTERNAL)
    if middle < 0 or middle >= (1 << 43):
        return _empty_row_trace(INTERNAL)
    d = middle
    v = d + EPSILON_CODE
    if not 0 < v < (1 << 44):
        return _empty_row_trace(INTERNAL)
    constant = d == 0
    reciprocal = 0 if constant else rsqrt_ref(v)
    if not constant and not 0 < reciprocal <= MAX_RSQRT_CODE:
        return _empty_row_trace(RSQRT_RANGE)

    y = np.empty(WIDTH, dtype=np.int64)
    for index in range(WIDTH):
        centered = (int(x[index]) << 6) - total
        if not -(1 << 22) <= centered < (1 << 22):
            return _empty_row_trace(INTERNAL)
        product = centered * reciprocal
        if not -(1 << 40) <= product < (1 << 40):
            return _empty_row_trace(INTERNAL)
        normalized = 0 if constant else rne_ref(product, 13)
        if not -(1 << 17) <= normalized < (1 << 17):
            return _empty_row_trace(NORMALIZED_RANGE)
        affine = normalized * int(gamma[index]) + (int(beta[index]) << 12)
        if not -(1 << 34) <= affine < (1 << 34):
            return _empty_row_trace(INTERNAL)
        output = rne_ref(affine, 12)
        if not -32768 <= output <= 32767:
            return _empty_row_trace(OUTPUT_RANGE)
        y[index] = output
    return {
        "error": OK, "y": y.astype(np.int16), "sum": total,
        "sumsq": square_total, "d": d, "v": v,
        "reciprocal": int(reciprocal), "constant": constant,
    }


@nb.njit(cache=True)
def _rne_numba(value, shift):
    if shift == 0:
        return value
    sign = -1 if value < 0 else 1
    magnitude = -value if value < 0 else value
    quotient = magnitude >> shift
    remainder = magnitude & ((np.int64(1) << shift) - 1)
    halfway = np.int64(1) << (shift - 1)
    if remainder > halfway or (remainder == halfway and (quotient & 1)):
        quotient += 1
    return sign * quotient


@nb.njit(cache=True)
def _isqrt_numba(value):
    remainder = value
    root = np.int64(0)
    bit = np.int64(1) << 62
    while bit > value:
        bit >>= 2
    while bit != 0:
        trial = root + bit
        if remainder >= trial:
            remainder -= trial
            root = (root >> 1) + bit
        else:
            root >>= 1
        bit >>= 2
    return root


@nb.njit(cache=True)
def _rsqrt_numba(variance):
    dividend = (np.int64(1) << 50) // variance
    remainder = (np.int64(1) << 50) % variance
    root = _isqrt_numba(dividend)
    square_remainder = dividend - root * root
    up = square_remainder > root
    if square_remainder == root:
        up = (4 * remainder > variance or
              (4 * remainder == variance and (root & 1)))
    return root + np.int64(up)


@nb.njit(parallel=True, cache=True)
def _ln_rows_kernel(x, gamma, beta):
    rows = x.shape[0]
    y = np.zeros((rows, WIDTH), dtype=np.int16)
    errors = np.zeros(rows, dtype=np.uint8)
    sums = np.zeros(rows, dtype=np.int32)
    sumsqs = np.zeros(rows, dtype=np.int64)
    ds = np.zeros(rows, dtype=np.int64)
    vs = np.zeros(rows, dtype=np.int64)
    reciprocals = np.zeros(rows, dtype=np.int32)
    constants = np.zeros(rows, dtype=np.bool_)
    for row in nb.prange(rows):
        total = np.int64(0)
        square_total = np.int64(0)
        for col in range(WIDTH):
            value = np.int64(x[row, col])
            total += value
            square_total += value * value
        if total < -(1 << 21) or total >= (1 << 21):
            errors[row] = INTERNAL
            continue
        if square_total < 0 or square_total >= (1 << 37):
            errors[row] = INTERNAL
            continue
        middle = (square_total << 6) - total * total
        if middle < 0 or middle >= (1 << 43):
            errors[row] = INTERNAL
            continue
        d = middle
        v = d + EPSILON_CODE
        if v <= 0 or v >= (1 << 44):
            errors[row] = INTERNAL
            continue
        constant = d == 0
        reciprocal = np.int64(0)
        if not constant:
            reciprocal = _rsqrt_numba(v)
            if reciprocal <= 0 or reciprocal > MAX_RSQRT_CODE:
                errors[row] = RSQRT_RANGE
                continue
        sums[row] = total
        sumsqs[row] = square_total
        ds[row] = d
        vs[row] = v
        reciprocals[row] = reciprocal
        constants[row] = constant
        for col in range(WIDTH):
            centered = (np.int64(x[row, col]) << 6) - total
            if centered < -(1 << 22) or centered >= (1 << 22):
                errors[row] = INTERNAL
                break
            product = centered * reciprocal
            if product < -(1 << 40) or product >= (1 << 40):
                errors[row] = INTERNAL
                break
            normalized = np.int64(0) if constant else _rne_numba(product, 13)
            if normalized < -(1 << 17) or normalized >= (1 << 17):
                errors[row] = NORMALIZED_RANGE
                break
            affine = (normalized * np.int64(gamma[row, col]) +
                      (np.int64(beta[row, col]) << 12))
            if affine < -(1 << 34) or affine >= (1 << 34):
                errors[row] = INTERNAL
                break
            output = _rne_numba(affine, 12)
            if output < -32768 or output > 32767:
                errors[row] = OUTPUT_RANGE
                break
            y[row, col] = output
    return y, errors, sums, sumsqs, ds, vs, reciprocals, constants


def ln_rows_numba(x_codes, gamma_codes, beta_codes):
    x = np.ascontiguousarray(x_codes, dtype=np.int16)
    gamma = np.ascontiguousarray(gamma_codes, dtype=np.int16)
    beta = np.ascontiguousarray(beta_codes, dtype=np.int16)
    if x.ndim != 2 or x.shape[1] != WIDTH or gamma.shape != (WIDTH,) or beta.shape != (WIDTH,):
        raise ValueError("PROTOCOL: expected X(rows,64), gamma(64), beta(64)")
    gamma = np.ascontiguousarray(np.broadcast_to(gamma, x.shape))
    beta = np.ascontiguousarray(np.broadcast_to(beta, x.shape))
    return _ln_rows_kernel(x, gamma, beta)


def ln_rows_serial(x_codes, gamma_codes, beta_codes):
    x = np.asarray(x_codes, dtype=np.int16)
    rows = x.shape[0]
    y = np.zeros((rows, WIDTH), dtype=np.int16)
    errors = np.zeros(rows, dtype=np.uint8)
    sums = np.zeros(rows, dtype=np.int32)
    sumsqs = np.zeros(rows, dtype=np.int64)
    ds = np.zeros(rows, dtype=np.int64)
    vs = np.zeros(rows, dtype=np.int64)
    reciprocals = np.zeros(rows, dtype=np.int32)
    constants = np.zeros(rows, dtype=np.bool_)
    gamma = np.asarray(gamma_codes, dtype=np.int16)
    beta = np.asarray(beta_codes, dtype=np.int16)
    for row in range(rows):
        gamma_row = gamma if gamma.ndim == 1 else gamma[row]
        beta_row = beta if beta.ndim == 1 else beta[row]
        trace = ln_row_ref(x[row], gamma_row, beta_row)
        y[row] = trace["y"]
        errors[row] = trace["error"]
        sums[row] = trace["sum"]
        sumsqs[row] = trace["sumsq"]
        ds[row] = trace["d"]
        vs[row] = trace["v"]
        reciprocals[row] = trace["reciprocal"]
        constants[row] = trace["constant"]
    return y, errors, sums, sumsqs, ds, vs, reciprocals, constants


def ln_q88(x, gamma_codes, beta_codes, backend="numba"):
    x_codes = quantize_codes(x, 8)
    shape = x_codes.shape
    flat = x_codes.reshape(-1, WIDTH)
    function = ln_rows_numba if backend == "numba" else ln_rows_serial
    result = function(flat, gamma_codes, beta_codes)
    y = result[0].astype(np.float64).reshape(shape) / 256.0
    return y, result[1:]


def self_test(random_rows=4096):
    rng = np.random.default_rng(20261107)
    xs = []
    gs = []
    bs = []
    for _ in range(random_rows):
        xs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
        gs.append(rng.integers(128, 513, WIDTH, dtype=np.int32))
        bs.append(rng.integers(-2048, 2049, WIDTH, dtype=np.int32))
    # A smaller extreme-parameter suite deliberately exercises OUTPUT_RANGE.
    for _ in range(256):
        xs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
        gs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
        bs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
    for value in (-32768, -2048, 0, 2048, 32767):
        xs.append(np.full(WIDTH, value, dtype=np.int32))
        gs.append(np.full(WIDTH, 256, dtype=np.int32))
        bs.append(np.arange(-32, 32, dtype=np.int32) * 64)
    for value in (-32768, -1024, 0, 1024, 32767):
        for delta in (-32, -1, 1, 31, 32, 96):
            row = np.full(WIDTH, value, dtype=np.int32)
            row[0] = np.clip(value + delta, -32768, 32767)
            xs.append(row)
            gs.append(np.full(WIDTH, 256, dtype=np.int32))
            bs.append(np.zeros(WIDTH, dtype=np.int32))
    alternating = np.full(WIDTH, -32768, dtype=np.int32)
    alternating[1::2] = 32767
    xs.append(alternating)
    gs.append(np.full(WIDTH, 256, dtype=np.int32))
    bs.append(np.zeros(WIDTH, dtype=np.int32))
    x = np.stack(xs).astype(np.int16)
    gamma = np.stack(gs).astype(np.int16)
    beta = np.stack(bs).astype(np.int16)

    serial = ln_rows_serial(x, gamma, beta)
    # The self-test varies parameters per row; the network API uses one shared
    # gamma/beta vector, so exercise the row-broadcast kernel explicitly here.
    batch = _ln_rows_kernel(np.ascontiguousarray(x), np.ascontiguousarray(gamma),
                            np.ascontiguousarray(beta))
    valid = serial[1] == OK
    # Invalid rows have no valid arithmetic result; compare their error codes,
    # and compare Y plus all arithmetic traces only where the row is legal.
    comparisons = [int(np.count_nonzero((batch[0] != serial[0]) & valid[:, None])),
                   int(np.count_nonzero(batch[1] != serial[1]))]
    comparisons += [int(np.count_nonzero((a != b) & valid))
                    for a, b in zip(batch[2:], serial[2:])]

    variance_mismatches = 0
    for row in range(x.shape[0]):
        values = [int(v) for v in x[row]]
        total = sum(values)
        direct = sum((64 * value - total) ** 2 for value in values)
        expected_d = 64 * sum(value * value for value in values) - total * total
        if direct != 64 * expected_d:
            variance_mismatches += 1

    rne_mismatches = 0
    rne_cases = 0
    for shift in (1, 6, 12, 13):
        for value in range(-1025, 1026):
            rne_cases += 1
            rne_mismatches += int(_rne_numba(value, shift) != rne_ref(value, shift))
    rsqrt_mismatches = 0
    rsqrt_cases = [1, 2, 268, 269, 270, 1 << 20, 1 << 28, (1 << 43) - 1]
    rsqrt_cases += rng.integers(269, 1 << 42, 4096).tolist()
    for variance in rsqrt_cases:
        rsqrt_mismatches += int(_rsqrt_numba(int(variance)) != rsqrt_ref(variance))

    error_histogram = {ERROR_NAMES[int(code)]: int(np.count_nonzero(serial[1] == code))
                       for code in np.unique(serial[1])}
    result = {
        "status": "PASS" if (not any(comparisons) and not variance_mismatches
                             and not rne_mismatches and not rsqrt_mismatches) else "FAIL",
        "contract": CONTRACT,
        "rows_cross_checked": int(x.shape[0]),
        "field_mismatch_counts": comparisons,
        "variance_identity_mismatches": variance_mismatches,
        "rne_cases": rne_cases,
        "rne_mismatches": rne_mismatches,
        "rsqrt_cases": len(rsqrt_cases),
        "rsqrt_mismatches": rsqrt_mismatches,
        "error_histogram": error_histogram,
        "backend": "Python arbitrary-precision integer + math.isqrt versus Numba int64 + bitwise isqrt",
    }
    if result["status"] != "PASS":
        raise AssertionError(result)
    return result


if __name__ == "__main__":
    import json
    output = Path(__file__).resolve().parents[1] / "results" / "network_q88" / "n0_unit.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    report = self_test()
    output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))
