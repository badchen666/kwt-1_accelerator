# coding=utf-8
"""Independent bit-exact golden for the real N6 RTL dump.

The execution environments used for RTL regression do not provide Numba.  A
small decorator-compatible fallback executes the *same* reference functions in
pure Python; no numerical expression or table generation rule is replaced.
"""
import json
import os
import sys
import types
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = ROOT / "mxfp8_verification_archive"
MODEL = ROOT / "vxe_design" / "model"
TOOLS = ROOT / "vxe_design" / "tools"
RESULT = Path(os.environ.get("N6_RESULT_DIR", str(ROOT / "vxe_design" / "results" / "encoder_n6")))


def install_numba_fallback():
    try:
        import numba  # noqa: F401
        return "numba"
    except ModuleNotFoundError:
        module = types.ModuleType("numba")

        def njit(*args, **kwargs):
            del kwargs
            if args and callable(args[0]):
                return args[0]
            return lambda function: function

        module.njit = njit
        module.prange = range
        sys.modules["numba"] = module
        return "pure_python_same_reference_functions"


BACKEND = install_numba_fallback()
sys.path.insert(0, str(ARCHIVE))
sys.path.insert(0, str(MODEL))
sys.path.insert(0, str(TOOLS))
from kwt_fx16_softmax import gemm_acc65  # noqa: E402
from kwt_golden import load_kwt1  # noqa: E402
from ln_q88_rsqrt_lut import ERROR_NAMES, ln_rows_lut_numba, make_lut  # noqa: E402
from gen_ln_q88_n5_vectors import make_entries  # noqa: E402


def read_hex(name):
    return [int(word, 16) for word in (RESULT / name).read_text(encoding="ascii").split()]


def read_packed(prefix, lines):
    codes = np.fromfile(RESULT / f"{prefix}_codes.bin", dtype=np.uint8).reshape(lines, 2, 32)
    scales = np.fromfile(RESULT / f"{prefix}_scales.bin", dtype=np.uint8).reshape(lines, 2)
    return codes, scales


def signed_q88_array(name, rows=100):
    values = np.asarray(read_hex(name), dtype=np.uint16).reshape(rows, 64)
    return values.astype(np.int32) - ((values.astype(np.int32) & 0x8000) << 1)


def tile_to_matrix(values, dtype):
    # NumPy 2 rejects Python integers above INT64_MAX in direct uint64 array
    # construction; object is only a transport for the 65-bit bit patterns.
    array = np.asarray(values, dtype=object).reshape(25, 16, 4, 4)
    return array.transpose(0, 2, 1, 3).reshape(100, 64)[:99].astype(dtype)


def acc65_to_q88(raw):
    output = np.zeros(raw.shape, dtype=np.int16)
    for row in range(raw.shape[0]):
        for col in range(raw.shape[1]):
            bits = int(raw[row, col]) & ((1 << 65) - 1)
            value = bits - (1 << 65) if bits & (1 << 64) else bits
            sign = value < 0
            magnitude = -value if sign else value
            truncated = (magnitude >> 24) & 0xFFFF
            guard = (magnitude >> 23) & 1
            sticky = int(bool(magnitude & ((1 << 23) - 1)))
            rounded = truncated + int(guard and (sticky or (truncated & 1)))
            limit = 32768 << 24
            if magnitude > limit if sign else magnitude >= limit:
                raise FloatingPointError(f"AWc Q8.8 range at ({row},{col})")
            if magnitude == 0:
                code = 0
            elif sign:
                code = -rounded
            elif rounded == 0x8000:
                code = 0x7FFF
            else:
                code = rounded
            if not -32768 <= code <= 32767:
                raise FloatingPointError(f"AWc rounded Q8.8 range at ({row},{col}): {code}")
            output[row, col] = code
    return output


def first_mismatch(actual, expected):
    locations = np.argwhere(actual != expected)
    if not len(locations):
        return None
    location = locations[0]
    index = tuple(int(value) for value in location)
    return {"index": index, "actual": int(actual[index]), "expected": int(expected[index])}


def main():
    layer = load_kwt1()["layers"][0]
    x_float = np.load(ARCHIVE / "golden" / "activations" / "sample00_down_layer00_in.npy")
    x_q88 = np.rint(x_float.astype(np.float64) * 256.0).astype(np.int16)
    bias_q88 = np.rint(np.asarray(layer["bc"], dtype=np.float64) * 256.0).astype(np.int16)
    gamma = np.rint(np.asarray(layer["g1"], dtype=np.float64) * 256.0).astype(np.int16)
    beta = np.rint(np.asarray(layer["be1"], dtype=np.float64) * 256.0).astype(np.int16)

    a_codes, a_scales = read_packed("a_mxfp8", 99)
    wc_codes, wc_scales = read_packed("wc_mxfp8", 64)
    golden_raw, golden_nan, golden_overflow = gemm_acc65(a_codes, a_scales, wc_codes, wc_scales)
    if np.any(golden_nan) or np.any(golden_overflow):
        raise FloatingPointError("golden AWc contains NaN/overflow")
    golden_raw_bits = np.empty(golden_raw.shape, dtype=object)
    for row in range(99):
        for col in range(64):
            golden_raw_bits[row, col] = int(golden_raw[row, col]) & ((1 << 65) - 1)
    rtl_raw = tile_to_matrix(read_hex("n6_acc65_raw.hex"), object)
    raw_mismatch = int(np.count_nonzero(rtl_raw != golden_raw_bits))
    raw_first = first_mismatch(rtl_raw, golden_raw_bits)

    golden_awc = acc65_to_q88(golden_raw_bits)
    rtl_awc = tile_to_matrix(read_hex("n6_awc_q88.hex"), np.uint16).astype(np.int32)
    rtl_awc -= (rtl_awc & 0x8000) << 1
    awc_mismatch = int(np.count_nonzero(rtl_awc != golden_awc.astype(np.int32)))

    residual_int = golden_awc.astype(np.int32) + x_q88.astype(np.int32) + bias_q88.astype(np.int32)[None, :]
    if np.any(residual_int < -32768) or np.any(residual_int > 32767):
        raise FloatingPointError("golden residual Q8.8 overflow")
    golden_residual = residual_int.astype(np.int16)
    rtl_residual = signed_q88_array("n6_residual_q88.hex")[:99]
    residual_mismatch = int(np.count_nonzero(rtl_residual != golden_residual.astype(np.int32)))

    golden_y, golden_errors, sums, sumsqs, ds, vs, reciprocals, constants = ln_rows_lut_numba(
        golden_residual, gamma, beta, make_lut(6), 6, 12)
    error_rows = np.argwhere(golden_errors != 0)
    if len(error_rows):
        row = int(error_rows[0, 0])
        raise FloatingPointError(f"golden LN row {row}: {ERROR_NAMES[int(golden_errors[row])]}")
    rtl_y = signed_q88_array("n6_y_q88.hex")[:99]
    y_mismatch = int(np.count_nonzero(rtl_y != golden_y.astype(np.int32)))
    rtl_y_errors = np.asarray(read_hex("n6_y_error.hex"), dtype=np.uint8).reshape(100, 64)[:99]
    y_error_count = int(np.count_nonzero(rtl_y_errors))

    padded_y = np.zeros((25, 4, 64), dtype=np.int16)
    padded_y.reshape(100, 64)[:99] = golden_y
    golden_entries = make_entries([group.tolist() for group in padded_y], partial_last=True)
    rtl_entry_data = read_hex("n6_entry_data.hex")
    rtl_entry_scale = read_hex("n6_entry_scale.hex")
    entry_data_mismatch = 0
    entry_scale_mismatch = 0
    entry_first = None
    for index, expected in enumerate(golden_entries):
        data_ok = rtl_entry_data[index] == expected["data"]
        scale_ok = rtl_entry_scale[index] == expected["scale"]
        entry_data_mismatch += int(not data_ok)
        entry_scale_mismatch += int(not scale_ok)
        if entry_first is None and not (data_ok and scale_ok):
            entry_first = {"entry": index, "data_ok": data_ok, "scale_ok": scale_ok,
                           "actual_scale": rtl_entry_scale[index], "expected_scale": expected["scale"]}

    report = {
        "status": "PASS" if not any((raw_mismatch, awc_mismatch, residual_mismatch,
                                     y_mismatch, y_error_count, entry_data_mismatch,
                                     entry_scale_mismatch)) else "FAIL",
        "backend": BACKEND,
        "input": "real KWT-1 layer0 sample00_down, C++-captured A and Wc MXFP8 operands",
        "valid_elements": 6336,
        "acc65_bit_mismatches": raw_mismatch,
        "acc65_first_mismatch": raw_first,
        "awc_q88_mismatches": awc_mismatch,
        "awc_first_mismatch": first_mismatch(rtl_awc, golden_awc.astype(np.int32)),
        "residual_q88_mismatches": residual_mismatch,
        "residual_first_mismatch": first_mismatch(rtl_residual, golden_residual.astype(np.int32)),
        "ln_y_q88_mismatches": y_mismatch,
        "ln_y_first_mismatch": first_mismatch(rtl_y, golden_y.astype(np.int32)),
        "ln_rtl_error_count": y_error_count,
        "ln_golden_error_count": int(np.count_nonzero(golden_errors)),
        "entry_count": len(golden_entries),
        "entry_data_mismatches": entry_data_mismatch,
        "entry_scale_mismatches": entry_scale_mismatch,
        "entry_first_mismatch": entry_first,
        "ln_diagnostics": {
            "sum_min": int(sums.min()), "sum_max": int(sums.max()),
            "sumsq_min": int(sumsqs.min()), "sumsq_max": int(sumsqs.max()),
            "variance_plus_epsilon_min": int(vs.min()), "variance_plus_epsilon_max": int(vs.max()),
            "constant_rows": int(np.count_nonzero(constants)),
        },
    }
    path = RESULT / "independent_numeric_check.json"
    path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"N6_INDEPENDENT_GOLDEN_{report['status']}")
    return 0 if report["status"] == "PASS" else 2


if __name__ == "__main__":
    raise SystemExit(main())
