# coding=utf-8
"""Normalized two-table rsqrt LUT for the Q8.8 LayerNorm contract.

The paper specifies a lookup-table architecture but no table format.  This
candidate normalizes V to [1,2), selects tables for even/odd binary exponents,
linearly interpolates Q1.17 nodes, and rounds the final U18.F11 result with RNE.
"""
import argparse
import json
import math
import sys
from pathlib import Path

import numba as nb
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))

from ln_q88_online import (
    EPSILON_CODE, ERROR_NAMES, INTERNAL, MAX_RSQRT_CODE, NORMALIZED_RANGE,
    OK, OUTPUT_RANGE, RSQRT_RANGE, WIDTH, ln_rows_serial, quantize_codes,
    rne_ref, rsqrt_ref,
)

CONTRACT = "LN64-Q88-RSQRT-NORM2-LUT-Q17-RNE-v1"
TABLE_FRAC = 17


def _round_float_rne(value):
    return int(round(value))


def make_lut(address_bits):
    entries = 1 << address_bits
    tables = np.empty((2, entries + 1), dtype=np.int32)
    for parity in (0, 1):
        for index in range(entries + 1):
            x = (1.0 + index / entries) * (1 << parity)
            tables[parity, index] = _round_float_rne((1 << TABLE_FRAC) / math.sqrt(x))
    return tables


def rsqrt_lut_ref(variance, tables, address_bits, fraction_bits):
    variance = int(variance)
    msb = variance.bit_length() - 1
    exponent = msb - 28
    parity = exponent & 1
    even_exponent = exponent - parity
    normalized = variance << (43 - msb)
    index = (normalized >> (43 - address_bits)) & ((1 << address_bits) - 1)
    fraction = (normalized >> (43 - address_bits - fraction_bits)) & ((1 << fraction_bits) - 1)
    y0 = int(tables[parity, index])
    y1 = int(tables[parity, index + 1])
    value = y0 + rne_ref((y1 - y0) * fraction, fraction_bits)
    shift = TABLE_FRAC - 11 + even_exponent // 2
    result = rne_ref(value, shift) if shift >= 0 else value << -shift
    return result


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
def _rsqrt_lut_numba(variance, tables, address_bits, fraction_bits):
    msb = 0
    temporary = variance
    while temporary > 1:
        temporary >>= 1
        msb += 1
    exponent = msb - 28
    parity = exponent & 1
    even_exponent = exponent - parity
    normalized = variance << (43 - msb)
    index = (normalized >> (43 - address_bits)) & ((1 << address_bits) - 1)
    fraction = ((normalized >> (43 - address_bits - fraction_bits)) &
                ((1 << fraction_bits) - 1))
    y0 = np.int64(tables[parity, index])
    y1 = np.int64(tables[parity, index + 1])
    value = y0 + _rne_numba((y1 - y0) * fraction, fraction_bits)
    shift = TABLE_FRAC - 11 + even_exponent // 2
    if shift >= 0:
        return _rne_numba(value, shift)
    return value << -shift


@nb.njit(parallel=True, cache=True)
def _ln_rows_lut_kernel(x, gamma, beta, tables, address_bits, fraction_bits):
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
            reciprocal = _rsqrt_lut_numba(v, tables, address_bits, fraction_bits)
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
            normalized = 0 if constant else _rne_numba(product, 13)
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


def ln_rows_lut_numba(x_codes, gamma_codes, beta_codes, tables,
                      address_bits=8, fraction_bits=12):
    x = np.ascontiguousarray(x_codes, dtype=np.int16)
    gamma = np.ascontiguousarray(gamma_codes, dtype=np.int16)
    beta = np.ascontiguousarray(beta_codes, dtype=np.int16)
    if x.ndim != 2 or x.shape[1] != WIDTH or gamma.shape != (WIDTH,) or beta.shape != (WIDTH,):
        raise ValueError("PROTOCOL: expected X(rows,64), gamma(64), beta(64)")
    gamma = np.ascontiguousarray(np.broadcast_to(gamma, x.shape))
    beta = np.ascontiguousarray(np.broadcast_to(beta, x.shape))
    return _ln_rows_lut_kernel(x, gamma, beta, tables, address_bits, fraction_bits)


def ln_q88_lut(x, gamma_codes, beta_codes, tables, address_bits=8, fraction_bits=12):
    x_codes = quantize_codes(x, 8)
    shape = x_codes.shape
    flat = x_codes.reshape(-1, WIDTH)
    result = ln_rows_lut_numba(flat, gamma_codes, beta_codes, tables,
                               address_bits, fraction_bits)
    y = result[0].astype(np.float64).reshape(shape) / 256.0
    return y, result[1:]


def save_tables(path, tables):
    path.parent.mkdir(parents=True, exist_ok=True)
    for parity in (0, 1):
        text = "".join(f"{int(value):05x}\n" for value in tables[parity])
        (path / f"rsqrt_lut_parity{parity}.mem").write_text(text, encoding="ascii")


def sweep(output_path):
    from gen_ln_q88_n3_vectors import n0_rows
    x = n0_rows()
    gamma = np.full(WIDTH, 256, dtype=np.int16)
    beta = np.zeros(WIDTH, dtype=np.int16)
    exact = ln_rows_serial(x, gamma, beta)
    rng = np.random.default_rng(20261107)
    random_vs = rng.integers(269, 1 << 43, 65536, dtype=np.int64)
    directed_vs = np.array([268, 269, 270, 1 << 20, 1 << 28, (1 << 43) - 1], dtype=np.int64)
    test_vs = np.concatenate((exact[5], random_vs, directed_vs))
    test_vs = test_vs[test_vs > 0]
    valid_v = test_vs > 0
    exact_r = np.array([rsqrt_ref(int(v)) for v in test_vs], dtype=np.int64)
    reports = []
    for address_bits in (4, 6, 8, 10):
        tables = make_lut(address_bits)
        actual = ln_rows_lut_numba(x, gamma, beta, tables, address_bits, 12)
        valid_rows = (exact[1] == OK) & (actual[1] == OK)
        y_mismatch = int(np.count_nonzero((actual[0] != exact[0]) & valid_rows[:, None]))
        y_abs_error = np.abs(actual[0].astype(np.int32) - exact[0].astype(np.int32))
        y_max_code = int(np.max(y_abs_error[valid_rows]))
        lut_r = np.array([rsqrt_lut_ref(int(v), tables, address_bits, 12) for v in test_vs], dtype=np.int64)
        r_error = lut_r - exact_r
        in_range = (exact_r > 0) & (exact_r <= MAX_RSQRT_CODE) & valid_v
        relative = np.abs(r_error[in_range].astype(np.float64) / exact_r[in_range])
        report = {
            "address_bits": address_bits,
            "entries_per_parity": (1 << address_bits) + 1,
            "total_table_bits": int(tables.size * 18),
            "n0_rows": int(x.shape[0]),
            "row_error_mismatches": int(np.count_nonzero(actual[1] != exact[1])),
            "n0_y_mismatches": y_mismatch,
            "n0_y_max_abs_code_error": y_max_code,
            "rsqrt_cases": int(len(test_vs)),
            "rsqrt_max_abs_code_error_in_range": int(np.max(np.abs(r_error[in_range]))),
            "rsqrt_max_relative_error_in_range": float(relative.max()),
            "rsqrt_mean_relative_error_in_range": float(relative.mean()),
            "serial_numba_r_mismatches": sum(
                int(rsqrt_lut_ref(int(v), tables, address_bits, 12) !=
                    _rsqrt_lut_numba(int(v), tables, address_bits, 12))
                for v in directed_vs
            ),
        }
        reports.append(report)
        print(json.dumps(report), flush=True)
    result = {"status": "PASS", "contract": CONTRACT, "fraction_bits": 12,
              "table_frac": TABLE_FRAC, "candidates": reports}
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("sweep", "tables"))
    parser.add_argument("--address-bits", type=int, default=8)
    parser.add_argument("--output", type=Path,
                        default=Path(__file__).resolve().parents[1] / "results" / "rsqrt_lut_sweep.json")
    args = parser.parse_args()
    if args.command == "sweep":
        sweep(args.output)
    else:
        tables = make_lut(args.address_bits)
        save_tables(args.output, tables)
        print(json.dumps({"status": "PASS", "address_bits": args.address_bits,
                          "entries_per_parity": len(tables[0]), "output": str(args.output)}))


if __name__ == "__main__":
    main()
