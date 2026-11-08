# coding=utf-8
"""Integer golden model for LN64-FX16-S11-G13-R10-v1.

The scalar reference uses Python integers and math.isqrt.  The batch backend
uses Numba/int64 and a bitwise integer square root; neither backend uses a
floating-point sqrt in the LayerNorm arithmetic.
"""
import math
from pathlib import Path

import numba as nb
import numpy as np

CONTRACT = "LN64-FX16-S11-G13-R10-v1"
WIDTH = 64
EPSILON_CODE = 67
MIN_NONCONSTANT_VARIANCE = 16385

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
    """Signed/unsigned RNE on magnitude, with exact halfway-to-even behavior."""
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
    """RNE(sqrt(2^46/variance)), including the exact rational tie case."""
    variance = int(variance)
    dividend, remainder = divmod(1 << 46, variance)
    root = math.isqrt(dividend)
    square_remainder = dividend - root * root
    up = square_remainder > root
    if square_remainder == root:
        up = (4 * remainder > variance or
              (4 * remainder == variance and (root & 1)))
    return root + int(up)


def quantize_codes(values, fraction_bits, signed_bits=16):
    """Convert binary-representable input values to fixed-point codes with RNE."""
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
        "mean": 0, "variance": 0, "reciprocal": 0, "constant": False,
    }


def ln_row_ref(x_codes, gamma_codes, beta_codes):
    """One-row independent scalar reference; all arithmetic is exact integer."""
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
    if not -(1 << 21) <= total < (1 << 21):
        return _empty_row_trace(INTERNAL)
    mean = rne_ref(total, 6)
    centered = x - mean
    if np.any(centered < -(1 << 16)) or np.any(centered >= (1 << 16)):
        return _empty_row_trace(INTERNAL)
    square_sum = sum(int(c) * int(c) for c in centered)
    if not 0 <= square_sum < (1 << 38):
        return _empty_row_trace(INTERNAL)
    variance = rne_ref(square_sum << 4, 6) + EPSILON_CODE
    if not 0 < variance < (1 << 36):
        return _empty_row_trace(INTERNAL)
    constant = bool(np.all(centered == 0))
    reciprocal = 0 if constant else rsqrt_ref(variance)
    if not constant and (variance < MIN_NONCONSTANT_VARIANCE or
                         not 0 < reciprocal <= 65535):
        return _empty_row_trace(RSQRT_RANGE)

    y = np.empty(WIDTH, dtype=np.int64)
    for index in range(WIDTH):
        c = int(centered[index])
        product = c * reciprocal
        if not -(1 << 32) <= product < (1 << 32):
            return _empty_row_trace(INTERNAL)
        normalized = 0 if constant else rne_ref(product, 9)
        if not -32768 <= normalized <= 32767:
            return _empty_row_trace(NORMALIZED_RANGE)
        affine = normalized * int(gamma[index]) + (int(beta[index]) << 12)
        if not -(1 << 32) <= affine < (1 << 32):
            return _empty_row_trace(INTERNAL)
        output = rne_ref(affine, 14)
        if not -32768 <= output <= 32767:
            return _empty_row_trace(OUTPUT_RANGE)
        y[index] = output
    return {
        "error": OK, "y": y.astype(np.int16), "mean": int(mean),
        "variance": int(variance), "reciprocal": int(reciprocal),
        "constant": constant,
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
    """Bit-by-bit integer square root, valid throughout nonnegative int64."""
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
    dividend = (np.int64(1) << 46) // variance
    remainder = (np.int64(1) << 46) % variance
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
    means = np.zeros(rows, dtype=np.int32)
    variances = np.zeros(rows, dtype=np.int64)
    reciprocals = np.zeros(rows, dtype=np.int32)
    constants = np.zeros(rows, dtype=np.bool_)
    for row in nb.prange(rows):
        total = np.int64(0)
        for col in range(WIDTH):
            total += x[row, col]
        if total < -(1 << 21) or total >= (1 << 21):
            errors[row] = INTERNAL
            continue
        mean = _rne_numba(total, 6)
        means[row] = mean
        square_sum = np.int64(0)
        constant = True
        for col in range(WIDTH):
            centered = np.int64(x[row, col]) - mean
            if centered < -(1 << 16) or centered >= (1 << 16):
                errors[row] = INTERNAL
                break
            if centered != 0:
                constant = False
            square_sum += centered * centered
        if errors[row] != OK:
            continue
        if square_sum < 0 or square_sum >= (1 << 38):
            errors[row] = INTERNAL
            continue
        variance = _rne_numba(square_sum << 4, 6) + EPSILON_CODE
        variances[row] = variance
        constants[row] = constant
        if variance <= 0 or variance >= (1 << 36):
            errors[row] = INTERNAL
            continue
        reciprocal = np.int64(0)
        if not constant:
            reciprocal = _rsqrt_numba(variance)
            if (variance < MIN_NONCONSTANT_VARIANCE or reciprocal <= 0 or
                    reciprocal > 65535):
                errors[row] = RSQRT_RANGE
                continue
        reciprocals[row] = reciprocal
        for col in range(WIDTH):
            centered = np.int64(x[row, col]) - mean
            product = centered * reciprocal
            if product < -(1 << 32) or product >= (1 << 32):
                errors[row] = INTERNAL
                break
            normalized = np.int64(0) if constant else _rne_numba(product, 9)
            if normalized < -32768 or normalized > 32767:
                errors[row] = NORMALIZED_RANGE
                break
            affine = (normalized * np.int64(gamma[row, col]) +
                      (np.int64(beta[row, col]) << 12))
            if affine < -(1 << 32) or affine >= (1 << 32):
                errors[row] = INTERNAL
                break
            output = _rne_numba(affine, 14)
            if output < -32768 or output > 32767:
                errors[row] = OUTPUT_RANGE
                break
            y[row, col] = output
    return y, errors, means, variances, reciprocals, constants


def ln_rows_numba(x_codes, gamma_codes, beta_codes):
    """Bit-exact batch backend. Inputs are (rows,64), gamma/beta are (64,)."""
    x = np.ascontiguousarray(x_codes, dtype=np.int16)
    gamma = np.ascontiguousarray(gamma_codes, dtype=np.int16)
    beta = np.ascontiguousarray(beta_codes, dtype=np.int16)
    if x.ndim != 2 or x.shape[1] != WIDTH or gamma.shape != (WIDTH,) or beta.shape != (WIDTH,):
        raise ValueError("PROTOCOL: expected X(rows,64), gamma(64), beta(64)")
    gamma = np.ascontiguousarray(np.broadcast_to(gamma, x.shape))
    beta = np.ascontiguousarray(np.broadcast_to(beta, x.shape))
    return _ln_rows_kernel(x, gamma, beta)


def ln_rows_serial(x_codes, gamma_codes, beta_codes):
    """Serial scalar batch wrapper used for independent cross-checking."""
    x = np.asarray(x_codes, dtype=np.int16)
    rows = x.shape[0]
    y = np.zeros((rows, WIDTH), dtype=np.int16)
    errors = np.zeros(rows, dtype=np.uint8)
    means = np.zeros(rows, dtype=np.int32)
    variances = np.zeros(rows, dtype=np.int64)
    reciprocals = np.zeros(rows, dtype=np.int32)
    constants = np.zeros(rows, dtype=np.bool_)
    for row in range(rows):
        trace = ln_row_ref(x[row], gamma_codes, beta_codes)
        y[row] = trace["y"]
        errors[row] = trace["error"]
        means[row] = trace["mean"]
        variances[row] = trace["variance"]
        reciprocals[row] = trace["reciprocal"]
        constants[row] = trace["constant"]
    return y, errors, means, variances, reciprocals, constants


def ln_fx16(x, gamma_codes, beta_codes, backend="numba"):
    """Quantize S16.F11 input and return float64 Y plus integer trace arrays."""
    x_codes = quantize_codes(x, 11)
    shape = x_codes.shape
    flat = x_codes.reshape(-1, WIDTH)
    function = ln_rows_numba if backend == "numba" else ln_rows_serial
    result = function(flat, gamma_codes, beta_codes)
    y = result[0].astype(np.float64).reshape(shape) / 2048.0
    return y, result[1:]


def self_test(random_rows=4096):
    """Directed and randomized scalar/Numba bit-exact cross-check."""
    rng = np.random.default_rng(20261106)
    xs = []
    gs = []
    bs = []
    for _ in range(random_rows):
        xs.append(rng.integers(-28000, 28001, WIDTH, dtype=np.int32))
        gs.append(rng.integers(6000, 12001, WIDTH, dtype=np.int32))
        bs.append(rng.integers(-2500, 2501, WIDTH, dtype=np.int32))
    for value in (-32768, -2048, 0, 2048, 32767):
        xs.append(np.full(WIDTH, value, dtype=np.int32))
        gs.append(np.full(WIDTH, 8192, dtype=np.int32))
        bs.append(np.arange(-32, 32, dtype=np.int32) * 64)
    for scale in (1, 2, 4, 16, 512):
        xs.append(np.rint(np.linspace(-1024, 1024, WIDTH) * scale / 2048).astype(np.int32))
        gs.append(np.full(WIDTH, 8192, dtype=np.int32))
        bs.append(np.zeros(WIDTH, dtype=np.int32))
    x = np.stack(xs).astype(np.int16)
    gamma = np.stack(gs).astype(np.int16)
    beta = np.stack(bs).astype(np.int16)

    serial_y = np.zeros_like(x)
    serial_e = np.zeros(x.shape[0], dtype=np.uint8)
    serial_m = np.zeros(x.shape[0], dtype=np.int32)
    serial_v = np.zeros(x.shape[0], dtype=np.int64)
    serial_r = np.zeros(x.shape[0], dtype=np.int32)
    serial_c = np.zeros(x.shape[0], dtype=np.bool_)
    for row in range(x.shape[0]):
        trace = ln_row_ref(x[row], gamma[row], beta[row])
        serial_y[row] = trace["y"]
        serial_e[row] = trace["error"]
        serial_m[row] = trace["mean"]
        serial_v[row] = trace["variance"]
        serial_r[row] = trace["reciprocal"]
        serial_c[row] = trace["constant"]
    batch = _ln_rows_kernel(np.ascontiguousarray(x), np.ascontiguousarray(gamma),
                            np.ascontiguousarray(beta))
    serial = (serial_y, serial_e, serial_m, serial_v, serial_r, serial_c)
    comparisons = [int(np.count_nonzero(a != b)) for a, b in zip(batch[:2], serial[:2])]
    valid = serial_e == OK
    # Invalid rows have no valid arithmetic result; their diagnostic fields are
    # intentionally don't-care beyond the common error code and zeroed Y.
    comparisons += [int(np.count_nonzero((a != b) & valid))
                    for a, b in zip(batch[2:], serial[2:])]

    rne_mismatches = 0
    rne_cases = 0
    for shift in (1, 2, 6, 9, 14):
        for value in range(-1025, 1026):
            rne_cases += 1
            rne_mismatches += int(_rne_numba(value, shift) != rne_ref(value, shift))
    rsqrt_mismatches = 0
    rsqrt_cases = [1, 2, 67, 16384, 16385, 16386, 1 << 20, 1 << 26,
                   (1 << 36) - 1]
    rsqrt_cases += rng.integers(16385, 1 << 30, 4096).tolist()
    for variance in rsqrt_cases:
        rsqrt_mismatches += int(_rsqrt_numba(int(variance)) != rsqrt_ref(variance))

    error_histogram = {ERROR_NAMES[int(code)]: int(np.count_nonzero(serial_e == code))
                       for code in np.unique(serial_e)}
    result = {
        "status": "PASS" if not any(comparisons) and not rne_mismatches and not rsqrt_mismatches else "FAIL",
        "contract": CONTRACT,
        "rows_cross_checked": int(x.shape[0]),
        "field_mismatch_counts": comparisons,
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
    output = Path(__file__).resolve().parents[1] / "results" / "ln_fx16_model_selftest.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    report = self_test()
    output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))
