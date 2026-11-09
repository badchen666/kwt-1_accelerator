# coding=utf-8
"""Localize the first failing 2x2 FFN1 task without relaxing numeric gates."""
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import verify_full_encoder_results as verify  # noqa: E402
import ffn_q88_gelu as ffn  # noqa: E402


def signed_raw(words):
    return np.asarray([
        (word & ((1 << 64) - 1)) - ((word >> 64) << 64)
        for word in words
    ], dtype=np.int64)


def check_fill_trace(name, codes, scales):
    lines = (verify.RESULT / name).read_text().splitlines()
    mismatches = []
    for line in lines:
        fields = line.split()
        entry = int(fields[0], 16)
        scale = int(fields[1], 16)
        data = b"".join(int(word, 16).to_bytes(4, "little") for word in fields[2:])
        group, kb = divmod(entry, 2)
        for lane in range(2):
            row = group * 2 + lane
            if row >= codes.shape[0]:
                continue
            expected_code = codes[row, kb]
            actual_code = np.frombuffer(data[lane * 32:(lane + 1) * 32], dtype=np.uint8)
            expected_scale = int(scales[row, kb])
            actual_scale = (scale >> (lane * 8)) & 0xFF
            if not np.array_equal(actual_code, expected_code) or actual_scale != expected_scale:
                mismatches.append((entry, lane, int(np.count_nonzero(actual_code != expected_code)),
                                   actual_scale, expected_scale))
    print(f"{name}: entries={len(lines)}, mismatching lanes={len(mismatches)}, first={mismatches[:8]}")


def main():
    tensors = verify.load_tensors()
    a_codes, a_scales = verify.read_packed("a_mxfp8", 99, 2)
    wc_codes, wc_scales = verify.read_packed("wc_mxfp8", 64, 2)
    expected_ln1_raw, ln1_nan, ln1_overflow = verify.gemm_acc65(
        a_codes, a_scales, wc_codes, wc_scales)
    if np.any(ln1_nan) or np.any(ln1_overflow):
        raise FloatingPointError("Golden AWc ACC65 NaN/overflow")
    x_q88 = np.rint(tensors["X"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16)
    bc_q88 = np.rint(tensors["bc"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    residual = x_q88.astype(np.int32) + bc_q88.astype(np.int32)[None, :]
    gamma = np.rint(tensors["g1_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    beta = np.rint(tensors["be1_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    print("LN1:", verify.check_ln("ln1", expected_ln1_raw, residual, gamma, beta))

    x1_codes, x1_scales = verify.read_packed("x1_mxfp8", 99, 2)
    w1_codes, w1_scales = verify.read_packed("w1_mxfp8", 256, 2)
    check_fill_trace("x1_ab0_fill.hex", x1_codes, x1_scales)
    check_fill_trace("w1_wb0_fill.hex", w1_codes, w1_scales)
    expected, nan, overflow = verify.gemm_acc65(x1_codes, x1_scales, w1_codes, w1_scales)
    if np.any(nan) or np.any(overflow):
        raise FloatingPointError("Golden FFN1 ACC65 NaN/overflow")

    trace = verify.RESULT / "ffn1_rtl_raw_c0_r0_error.hex"
    actual = signed_raw([int(text, 16) for text in trace.read_text().split()])
    actual = actual.reshape(8, 64, 2, 2).transpose(0, 2, 1, 3).reshape(16, 128)
    golden = expected[:16, :128]
    locations = np.argwhere(actual != golden)
    print(f"ACC65 mismatches: {len(locations)} / {actual.size}")
    for row, col in locations[:12]:
        print(f"  ({row},{col}): actual={actual[row,col]} golden={golden[row,col]}")
    print("ACC65 mismatches against W1 high half:", mismatch := int(np.count_nonzero(actual != expected[:16, 128:256])))
    for value in actual.ravel()[:4]:
        matches = np.argwhere(expected == value)
        print(f"  raw value {value} Golden locations:", matches[:8].tolist())

    bias = ffn.quantize_q88_float(tensors["b1"].view(np.float32)).ravel()[:128]
    for name, raw in (("golden", golden), ("rtl", actual)):
        hidden, errors = ffn._acc65_to_q88_numba(
            raw, np.zeros(raw.shape, dtype=np.bool_), np.zeros(raw.shape, dtype=np.bool_))
        summed = hidden.astype(np.int32) + bias.astype(np.int32)[None, :]
        bias_errors = (summed < -32768) | (summed > 32767)
        print(f"{name}: ACC65->Q8.8 errors={np.count_nonzero(errors)}, "
              f"bias overflows={np.count_nonzero(bias_errors)}, "
              f"sum range=[{summed.min()},{summed.max()}]")
        error_locations = np.argwhere((errors != 0) | bias_errors)
        for row, col in error_locations[:12]:
            print(f"  ({row},{col}): raw={raw[row,col]} hidden={hidden[row,col]} "
                  f"bias={bias[col]} sum={summed[row,col]} convert_error={errors[row,col]}")

    golden_hidden, _ = ffn._acc65_to_q88_numba(
        expected, np.zeros(expected.shape, dtype=np.bool_), np.zeros(expected.shape, dtype=np.bool_))
    golden_summed = golden_hidden.astype(np.int32) + ffn.quantize_q88_float(
        tensors["b1"].view(np.float32)).astype(np.int32).ravel()[None, :]
    spill_lines = (verify.RESULT / "ffn1_spill_c0_r0_error.txt").read_text().splitlines()
    print("Spill FIFO versus Golden:")
    for line in spill_lines[1:]:
        fields = line.split()
        data = int(fields[1].split("=")[1], 16)
        group = int(fields[3].split("=")[1], 16)
        col_tile = int(fields[4].split("=")[1], 16)
        actual_q88 = [(data >> (16 * lane)) & 0xFFFF for lane in range(4)]
        print(f"  {fields[0]} group={group} col={col_tile}")
        for lane, code in enumerate(actual_q88):
            row = group * 2 + (lane >> 1)
            col = col_tile * 2 + (lane & 1)
            signed_code = code - (code >> 15 << 16)
            print(f"    lane={lane} ({row},{col}): actual_q88={signed_code} "
                  f"golden_q88={golden_hidden[row,col]} bias_sum_golden={golden_summed[row,col]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
