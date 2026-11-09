# coding=utf-8
"""Independent bit-exact numeric checks for the complete real-RTL Encoder dump.

The measured path includes RTL Q8.8 conversion, bias, LUT GELU and MXFP8
quantization.  This script independently recomputes those stages from captured
RTL ACC65 traces and compares every dumped result against the integer Golden.
"""
import json
import math
import os
import struct
import sys
import types
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / "model" / "reference"
RESULT = Path(os.environ.get("FULL_RESULT_DIR", str(ROOT / "sim" / "results" / "encoder_full")))
INPUT = Path(os.environ.get("FULL_INPUT", str(ROOT / "sim" / "data" / "kwt1_layer0_full.bin")))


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
sys.path.insert(0, str(ROOT / "model"))
sys.path.insert(0, str(ROOT / "tools"))
from kwt_bitexact import _gemm_f32, _q_w, gemm_bits  # noqa: E402
from kwt_fx16_softmax import attention_fx16, gemm_acc65  # noqa: E402
from ln_q88_rsqrt_lut import ERROR_NAMES, ln_rows_lut_numba, make_lut  # noqa: E402
from gen_ln_q88_n5_vectors import quantize_signed, signed_scale  # noqa: E402
from ffn_q88_gelu import CONTRACT as FFN1_RTL_CONTRACT, ffn1_q88  # noqa: E402
import fp32_add  # noqa: E402


def read_hex(name):
    return [int(word, 16) for word in (RESULT / name).read_text(encoding="ascii").split()]


def read_packed(prefix, lines, kblocks):
    codes = np.fromfile(RESULT / f"{prefix}_codes.bin", dtype=np.uint8).reshape(lines, kblocks, 32)
    scales = np.fromfile(RESULT / f"{prefix}_scales.bin", dtype=np.uint8).reshape(lines, kblocks)
    return codes, scales


def check_attention(tensors):
    """Recompute Attention from source X/weights, not from captured RTL intermediates."""
    x = tensors["X"].view(np.float32)
    q = _gemm_f32(x, _q_w(tensors["Wq"].view(np.float32)))
    k = _gemm_f32(x, _q_w(tensors["Wk"].view(np.float32)))
    v = _gemm_f32(x, _q_w(tensors["Wv"].view(np.float32)))
    expected_attn, expected_fx, expected_p_codes, expected_p_scales = attention_fx16(q, k, v)

    # Use this file's independent bit-level encoder: +0 is canonical 0x00,
    # unlike kwt_bitexact's historical 0x80 zero-code compatibility quirk.
    expected_q_codes, expected_q_scales = quantize_mxfp8(q)
    expected_k_codes, expected_k_scales = quantize_mxfp8(k)
    expected_v_codes, expected_v_scales = quantize_mxfp8(
        np.pad(v.T.astype(np.float32), ((0, 0), (0, 29))))
    expected_a_codes, expected_a_scales = quantize_mxfp8(expected_attn)
    actual_q_codes, actual_q_scales = read_packed("q_mxfp8", 99, 2)
    actual_k_codes, actual_k_scales = read_packed("k_mxfp8", 99, 2)
    actual_v_codes, actual_v_scales = read_packed("v_mxfp8", 64, 4)
    actual_a_codes, actual_a_scales = read_packed("a_mxfp8", 99, 2)
    # V uses (K-block, column, element) FP32 writeback.  Only 99 sequence rows
    # are real; the 29 padded rows do not participate in PV.
    actual_v_fp32 = np.fromfile(
        RESULT / "v_fp32.bin", dtype="<u4").reshape(4, 64, 32).transpose(0, 2, 1).reshape(128, 64)[:99]
    expected_v_fp32 = v.astype(np.float32).view(np.uint32)
    valid_v_mask = np.zeros((64, 4, 32), dtype=bool)
    for block in range(4):
        valid_v_mask[:, block, :max(0, min(32, 99 - block * 32))] = True

    raw_entries = (RESULT / "p_entries.bin").read_bytes()
    if len(raw_entries) != 200 * 66:
        raise ValueError(f"unexpected P entry byte count: {len(raw_entries)}")
    actual_p_codes = np.empty((99, 4, 32), dtype=np.uint8)
    actual_p_scales = np.empty((99, 4), dtype=np.uint8)
    for row in range(99):
        row_group, lane = divmod(row, 2)
        for block in range(4):
            offset = (row_group * 4 + block) * 66
            actual_p_codes[row, block] = np.frombuffer(
                raw_entries[offset + lane * 32:offset + lane * 32 + 32], dtype=np.uint8)
            actual_p_scales[row, block] = raw_entries[offset + 64 + lane]

    return {
        "source": "input X and FP32 Wq/Wk/Wv; independent MXFP8 GEMM and integer FX16 Softmax",
        "qk_fx16_elements": int(expected_fx.size),
        "q_mxfp8_code_mismatches": mismatch_count(actual_q_codes, expected_q_codes),
        "q_mxfp8_scale_mismatches": mismatch_count(actual_q_scales, expected_q_scales),
        "k_mxfp8_code_mismatches": mismatch_count(actual_k_codes, expected_k_codes),
        "k_mxfp8_scale_mismatches": mismatch_count(actual_k_scales, expected_k_scales),
        "v_fp32_bit_mismatches": mismatch_count(actual_v_fp32, expected_v_fp32),
        "v_mxfp8_code_mismatches": mismatch_count(actual_v_codes[valid_v_mask], expected_v_codes[valid_v_mask]),
        "v_mxfp8_scale_mismatches": mismatch_count(actual_v_scales, expected_v_scales),
        "valid_v_codes": int(np.count_nonzero(valid_v_mask)),
        "v_padded_codes_excluded": int(valid_v_mask.size - np.count_nonzero(valid_v_mask)),
        "p_code_mismatches": mismatch_count(actual_p_codes, expected_p_codes),
        "p_scale_mismatches": mismatch_count(actual_p_scales, expected_p_scales),
        "p_code_first_mismatch": first_mismatch(actual_p_codes, expected_p_codes),
        "p_scale_first_mismatch": first_mismatch(actual_p_scales, expected_p_scales),
        "a_mxfp8_code_mismatches": mismatch_count(actual_a_codes, expected_a_codes),
        "a_mxfp8_scale_mismatches": mismatch_count(actual_a_scales, expected_a_scales),
        "a_code_first_mismatch": first_mismatch(actual_a_codes, expected_a_codes),
        "a_scale_first_mismatch": first_mismatch(actual_a_scales, expected_a_scales),
        "valid_p_codes": int(expected_p_codes.size),
        "valid_p_scales": int(expected_p_scales.size),
    }


def load_tensors():
    data = INPUT.read_bytes()
    magic, version, rows, cols, count = struct.unpack_from("<5I", data)
    assert (magic, version, rows, cols) == (0x4B575431, 1, 99, 64)
    offset = 20
    tensors = {}
    for _ in range(count):
        raw_name, height, width = struct.unpack_from("<32sII", data, offset)
        offset += 40
        name = raw_name.split(b"\0", 1)[0].decode("ascii")
        tensors[name] = np.frombuffer(data, dtype="<u4", count=height * width,
                                      offset=offset).reshape(height, width).copy()
        offset += height * width * 4
    assert offset == len(data)
    return tensors


def tile_to_matrix(values, dtype):
    array = np.asarray(values, dtype=object).reshape(50, 32, 2, 2)
    return array.transpose(0, 2, 1, 3).reshape(100, 64)[:99].astype(dtype)


def make_entries_2x2(groups):
    """Independent two-row signed-MXFP8 Entry encoder for the 528-bit format."""
    entries = []
    for group_index, rows in enumerate(groups):
        for block_index in range(2):
            data_bytes, scales = [], []
            for row in range(2):
                valid = not (group_index == 49 and row == 1)
                values = rows[row][block_index * 32:(block_index + 1) * 32] if valid else [0] * 32
                maximum = max(abs(value) for value in values) if valid else 0
                scale = signed_scale(maximum) if valid else 127
                codes = [quantize_signed(value, scale) if valid else 0x80 for value in values]
                data_bytes.extend(codes)
                scales.append(scale)
            entries.append({
                "data": sum(value << (8 * index) for index, value in enumerate(data_bytes)),
                "scale": sum(value << (8 * index) for index, value in enumerate(scales)),
            })
    return entries


def signed_q88(name):
    values = np.asarray(read_hex(name), dtype=np.uint16).reshape(100, 64)[:99]
    return values.astype(np.int32) - ((values.astype(np.int32) & 0x8000) << 1)


def raw_bits(values):
    result = np.empty(values.shape, dtype=object)
    for index in np.ndindex(values.shape):
        result[index] = int(values[index]) & ((1 << 65) - 1)
    return result


def acc65_to_q88(raw):
    output = np.zeros(raw.shape, dtype=np.int16)
    for row, col in np.ndindex(raw.shape):
        bits = int(raw[row, col]) & ((1 << 65) - 1)
        value = bits - (1 << 65) if bits & (1 << 64) else bits
        sign = value < 0
        magnitude = -value if sign else value
        truncated = (magnitude >> 24) & 0xFFFF
        guard = (magnitude >> 23) & 1
        sticky = int(bool(magnitude & ((1 << 23) - 1)))
        rounded = truncated + int(guard and (sticky or (truncated & 1)))
        limit = 32768 << 24
        if (magnitude > limit) if sign else (magnitude >= limit):
            raise FloatingPointError(f"ACC65-to-Q8.8 range at ({row},{col})")
        if magnitude == 0:
            code = 0
        elif sign:
            code = -rounded
        elif rounded == 0x8000:
            code = 0x7FFF
        else:
            code = rounded
        if not -32768 <= code <= 32767:
            raise FloatingPointError(f"rounded Q8.8 range at ({row},{col}): {code}")
        output[row, col] = code
    return output


def mismatch_count(actual, expected):
    return int(np.count_nonzero(np.asarray(actual) != np.asarray(expected)))


def first_mismatch(actual, expected):
    actual, expected = np.asarray(actual), np.asarray(expected)
    locations = np.argwhere(actual != expected)
    if not len(locations):
        return None
    index = tuple(int(value) for value in locations[0])
    return {"index": index, "actual": int(actual[index]), "expected": int(expected[index])}


def f32_bits(value):
    return struct.unpack("<I", struct.pack("<f", float(value)))[0]


def scale_from_absmax(absmax):
    bits = f32_bits(absmax)
    exponent, mantissa = (bits >> 23) & 0xFF, bits & 0x7FFFFF
    if exponent == 0xFF:
        return 254 if mantissa == 0 else 0
    if exponent == 0:
        return 0
    return max(0, min(254, exponent - 8 + int(mantissa > 0x600000)))


def encode_e4m3(value, scale):
    bits = f32_bits(value)
    sign = 0x80 if bits & 0x80000000 else 0
    exponent, mantissa = (bits >> 23) & 0xFF, bits & 0x7FFFFF
    if exponent == 0xFF:
        return 0 if mantissa else sign | 0x7E
    if exponent == 0 and mantissa == 0:
        return sign
    if exponent:
        significand = 0x800000 | mantissa
        e2 = exponent - scale
    else:
        leading_zeroes = 23
        for index in range(23):
            if mantissa & (1 << (22 - index)):
                leading_zeroes = index
                break
        significand = (mantissa << (leading_zeroes + 1)) & 0xFFFFFF
        e2 = -leading_zeroes - scale
    if e2 > 8:
        return sign | 0x7E
    if e2 >= -6:
        kept = (significand >> 20) & 7
        guard = (significand >> 19) & 1
        sticky = bool(significand & 0x7FFFF)
        rounded = kept + int(bool(guard and (sticky or (kept & 1))))
        if rounded == 8:
            rounded = 0
            e2 += 1
        if e2 > 8 or (e2 == 8 and rounded > 6):
            return sign | 0x7E
        return sign | (((e2 + 7) & 0xF) << 3) | (rounded & 7)
    if e2 >= -10:
        shift = 14 - e2
        quotient = significand >> shift
        remainder = significand & ((1 << shift) - 1)
        half = 1 << (shift - 1)
        quotient += int(remainder > half or (remainder == half and (quotient & 1)))
        return sign | (quotient & 0xF)
    return sign


def quantize_mxfp8(matrix):
    matrix = np.asarray(matrix, dtype=np.float32)
    rows, cols = matrix.shape
    assert cols % 32 == 0
    codes = np.empty((rows, cols // 32, 32), dtype=np.uint8)
    scales = np.empty((rows, cols // 32), dtype=np.uint8)
    for row in range(rows):
        for block in range(cols // 32):
            values = matrix[row, block * 32:(block + 1) * 32]
            absmax = np.max(np.abs(values))
            scale = scale_from_absmax(absmax)
            scales[row, block] = scale
            for lane, value in enumerate(values):
                codes[row, block, lane] = encode_e4m3(value, scale)
    return codes, scales


def check_ln(prefix, expected_raw, residual, gamma, beta):
    actual_raw = tile_to_matrix(read_hex(f"{prefix}_acc65_raw.hex"), object)
    golden_raw = raw_bits(expected_raw)
    golden_awc = acc65_to_q88(golden_raw)
    actual_awc_signed = tile_to_matrix(read_hex(f"{prefix}_awc_q88.hex"), np.uint16).astype(np.int32)
    actual_awc_signed -= (actual_awc_signed & 0x8000) << 1
    golden_residual = golden_awc.astype(np.int32) + residual.astype(np.int32)
    if np.any(golden_residual < -32768) or np.any(golden_residual > 32767):
        raise FloatingPointError(f"{prefix} residual Q8.8 overflow")
    golden_residual = golden_residual.astype(np.int16)
    actual_residual = signed_q88(f"{prefix}_residual_q88.hex")
    golden_y, golden_errors, sums, sumsqs, ds, vs, reciprocals, constants = ln_rows_lut_numba(
        golden_residual, gamma, beta, make_lut(6), 6, 12)
    if np.any(golden_errors):
        row = int(np.argwhere(golden_errors != 0)[0, 0])
        raise FloatingPointError(f"{prefix} golden LN row {row}: {ERROR_NAMES[int(golden_errors[row])]}")
    actual_y = signed_q88(f"{prefix}_y_q88.hex")
    actual_errors = np.asarray(read_hex(f"{prefix}_y_error.hex"), dtype=np.uint8).reshape(100, 64)[:99]
    padded_y = np.zeros((50, 2, 64), dtype=np.int16)
    padded_y.reshape(100, 64)[:99] = golden_y
    expected_entries = make_entries_2x2([group.tolist() for group in padded_y])
    actual_entry_data = read_hex(f"{prefix}_entry_data.hex")
    actual_entry_scale = read_hex(f"{prefix}_entry_scale.hex")
    entry_data_mismatches = sum(actual_entry_data[index] != entry["data"]
                                for index, entry in enumerate(expected_entries))
    entry_scale_mismatches = sum(actual_entry_scale[index] != entry["scale"]
                                 for index, entry in enumerate(expected_entries))
    return {
        "acc65_bit_mismatches": mismatch_count(actual_raw, golden_raw),
        "acc65_first_mismatch": first_mismatch(actual_raw, golden_raw),
        "awc_q88_mismatches": mismatch_count(actual_awc_signed, golden_awc.astype(np.int32)),
        "residual_q88_mismatches": mismatch_count(actual_residual, golden_residual.astype(np.int32)),
        "residual_first_mismatch": first_mismatch(actual_residual, golden_residual.astype(np.int32)),
        "ln_y_q88_mismatches": mismatch_count(actual_y, golden_y.astype(np.int32)),
        "ln_y_first_mismatch": first_mismatch(actual_y, golden_y.astype(np.int32)),
        "ln_rtl_error_count": int(np.count_nonzero(actual_errors)),
        "entry_count": len(expected_entries),
        "entry_data_mismatches": int(entry_data_mismatches),
        "entry_scale_mismatches": int(entry_scale_mismatches),
        "diagnostics": {
            "sum_range": [int(sums.min()), int(sums.max())],
            "sumsq_range": [int(sumsqs.min()), int(sumsqs.max())],
            "variance_plus_epsilon_range": [int(vs.min()), int(vs.max())],
            "constant_rows": int(np.count_nonzero(constants)),
        },
    }


def zero_mismatches(section):
    return sum(value for key, value in section.items()
               if key.endswith("mismatches") or key == "ln_rtl_error_count")


def main():
    tensors = load_tensors()
    system = json.loads((RESULT / "summary.json").read_text(encoding="utf-8"))
    if system.get("status") != "RTL_COMPLETE_PASS_PENDING_GOLDEN":
        raise RuntimeError("RTL protocol/timing regression did not pass")

    attention = check_attention(tensors)
    rtl_gelu = system.get("gelu_model", "").startswith("RTL Q8.8")
    x1_codes, x1_scales = read_packed("x1_mxfp8", 99, 2)
    w1_codes, w1_scales = read_packed("w1_mxfp8", 256, 2)
    actual_g_codes, actual_g_scales = read_packed("g_mxfp8", 99, 8)
    if rtl_gelu:
        expected_ffn1_raw, ffn1_nan, ffn1_overflow = gemm_acc65(
            x1_codes, x1_scales, w1_codes, w1_scales)
        if np.any(ffn1_nan) or np.any(ffn1_overflow):
            raise FloatingPointError("golden FFN1 ACC65 NaN/overflow")
        expected_gelu_q88, expected_g_codes, expected_g_scales, ffn1_stats = ffn1_q88(
            expected_ffn1_raw, ffn1_nan, ffn1_overflow, tensors["b1"].view(np.float32), bias_mode="post")
        # The 2x2 engine splits FFN1 into two 128-column halves and seven row
        # windows.  Check every captured ACC65 tile and GELU vector independently
        # instead of inferring correctness from the final packed G matrix alone.
        expected_raw_padded = np.zeros((100, 256), dtype=np.int64)
        expected_raw_padded[:99] = expected_ffn1_raw
        expected_gelu_padded = np.zeros((100, 256), dtype=np.int16)
        expected_gelu_padded[:99] = expected_gelu_q88
        rtl_raw_mismatches = 0
        rtl_gelu_mismatches = 0
        row_offsets = (0, 16, 32, 48, 64, 80, 96)
        row_counts = (16, 16, 16, 16, 16, 16, 3)
        trace_specs = [(column_half, row_offset, rows)
                       for column_half in range(2)
                       for row_offset, rows in zip(row_offsets, row_counts)]
        for column_half, row_offset, rows in trace_specs:
            suffix = f"c{column_half}_r{row_offset}"
            groups = (rows + 1) // 2
            raw_words = [int(text, 16) for text in (
                RESULT / f"ffn1_rtl_raw_{suffix}.hex").read_text().split()]
            signed = [(word & ((1 << 64) - 1)) - ((word >> 64) << 64)
                      for word in raw_words]
            actual_raw = np.asarray(signed, dtype=np.int64).reshape(
                groups, 64, 2, 2).transpose(0, 2, 1, 3).reshape(groups * 2, 128)
            row_stop = row_offset + groups * 2
            column_start = column_half * 128
            column_stop = column_start + 128
            rtl_raw_mismatches += mismatch_count(
                actual_raw, expected_raw_padded[row_offset:row_stop, column_start:column_stop])
            activated_words = np.asarray([int(text, 16) for text in (
                RESULT / f"ffn1_rtl_raw_{suffix}_activated.hex").read_text().split()],
                dtype=np.uint16)
            actual_activated = activated_words.reshape(
                groups, 64, 2, 2).transpose(0, 2, 1, 3).reshape(groups * 2, 128)
            actual_activated = actual_activated.astype(np.int32) - (
                (actual_activated.astype(np.int32) & 0x8000) << 1)
            rtl_gelu_mismatches += mismatch_count(
                actual_activated,
                expected_gelu_padded[row_offset:row_stop, column_start:column_stop].astype(np.int32))
        ffn1 = {
            "contract": FFN1_RTL_CONTRACT,
            "ffn1_acc65_rtl_bit_mismatches": rtl_raw_mismatches,
            "gelu_q88_rtl_mismatches": rtl_gelu_mismatches,
            "g_mxfp8_code_mismatches": mismatch_count(actual_g_codes, expected_g_codes),
            "g_mxfp8_scale_mismatches": mismatch_count(actual_g_scales, expected_g_scales),
            "g_code_first_mismatch": first_mismatch(actual_g_codes, expected_g_codes),
            "g_scale_first_mismatch": first_mismatch(actual_g_scales, expected_g_scales),
            "rtl_trace_row_groups_checked": 100,
            "rtl_trace_acc_tiles_checked": 6400,
            "rtl_trace_gelu_vectors_checked": 6400,
            "gelu_elements": int(expected_gelu_q88.size),
            "g_real_blocks": int(actual_g_scales.size),
            "conversion_errors": ffn1_stats["conversion_errors"],
        }
        scope = "RTL Attention/AWc/FFN1 ACC65+Q8.8+bias+LUT GELU+MXFP8/FFN2/residuals/LNs; independent integer Golden"
    else:
        expected_ffn1 = gemm_bits(x1_codes, x1_scales, w1_codes, w1_scales)
        expected_bias, bias_errors = fp32_add.bits(
            expected_ffn1.ravel(), np.broadcast_to(tensors["b1"].ravel(), (99, 256)).ravel())
        if np.any(bias_errors):
            raise FloatingPointError("golden FFN1 bias FP32 add error")
        actual_bias_parts = [np.fromfile(RESULT / f"ffn1_c{chunk}_bias_fp32.bin", dtype="<u4").reshape(rows, 256)
                             for chunk, rows in enumerate((32, 32, 32, 3))]
        actual_bias = np.concatenate(actual_bias_parts, axis=0)
        actual_gelu_parts = [np.fromfile(RESULT / f"ffn1_c{chunk}_gelu_fp32.bin", dtype="<u4").reshape(rows, 256)
                             for chunk, rows in enumerate((32, 32, 32, 3))]
        actual_gelu = np.concatenate(actual_gelu_parts, axis=0)
        gelu_input = actual_bias.view(np.float32).astype(np.float64).ravel()
        expected_gelu = np.asarray([f32_bits(0.5 * float(value) *
                                            (1.0 + math.erf(float(value) / math.sqrt(2.0))))
                                    for value in gelu_input], dtype=np.uint32).reshape(99, 256)
        expected_g_codes, expected_g_scales = quantize_mxfp8(actual_gelu.view(np.float32))
        ffn1 = {
            "ffn1_bias_fp32_bit_mismatches": mismatch_count(actual_bias, expected_bias.reshape(99, 256)),
            "ffn1_bias_first_mismatch": first_mismatch(actual_bias, expected_bias.reshape(99, 256)),
            "gelu_fp32_bit_mismatches": mismatch_count(actual_gelu, expected_gelu),
            "gelu_first_mismatch": first_mismatch(actual_gelu, expected_gelu),
            "g_mxfp8_code_mismatches": mismatch_count(actual_g_codes, expected_g_codes),
            "g_mxfp8_scale_mismatches": mismatch_count(actual_g_scales, expected_g_scales),
            "bias_elements": int(actual_bias.size),
            "gelu_elements": int(actual_gelu.size),
            "g_real_blocks": int(actual_g_scales.size),
        }
        scope = "RTL Attention operands/AWc/FFN1/FFN2/residuals/LNs/quantizers; software exact-erf GELU from RTL bias bits"

    w2_codes, w2_scales = read_packed("w2_mxfp8", 64, 8)
    expected_ln2_raw, ln2_nan, ln2_overflow = gemm_acc65(
        actual_g_codes, actual_g_scales, w2_codes, w2_scales)
    if np.any(ln2_nan) or np.any(ln2_overflow):
        raise FloatingPointError("golden FFN2 ACC65 NaN/overflow")

    a_codes, a_scales = read_packed("a_mxfp8", 99, 2)
    wc_codes, wc_scales = read_packed("wc_mxfp8", 64, 2)
    expected_ln1_raw, ln1_nan, ln1_overflow = gemm_acc65(a_codes, a_scales, wc_codes, wc_scales)
    if np.any(ln1_nan) or np.any(ln1_overflow):
        raise FloatingPointError("golden AWc ACC65 NaN/overflow")
    x_q88 = np.rint(tensors["X"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16)
    bc_q88 = np.rint(tensors["bc"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    ln1_residual = x_q88.astype(np.int32) + bc_q88.astype(np.int32)[None, :]
    gamma1 = np.rint(tensors["g1_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    beta1 = np.rint(tensors["be1_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    gamma2 = np.rint(tensors["g2_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    beta2 = np.rint(tensors["be2_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    b2_q88 = np.rint(tensors["b2_q88"].view(np.float32).astype(np.float64) * 256.0).astype(np.int16).ravel()
    ln1 = check_ln("ln1", expected_ln1_raw, ln1_residual, gamma1, beta1)
    actual_x1_q88 = signed_q88("ln1_y_q88.hex")
    ln2_residual = actual_x1_q88.astype(np.int32) + b2_q88.astype(np.int32)[None, :]
    ln2 = check_ln("ln2", expected_ln2_raw, ln2_residual, gamma2, beta2)

    report = {
        "status": "PASS",
        "backend": BACKEND,
        "scope": scope,
        "valid_ln_elements_each": 6336,
        "attention": attention,
        "ffn1_and_gelu": ffn1,
        "ln1": ln1,
        "ln2": ln2,
        "ln2_residual_source": "captured RTL LN1 Y Q8.8 (X1), not original X",
        "protocol": {
            "ln1_entries": system["ln1_entries"], "ln2_entries": system["ln2_entries"],
            "total_y_sram_writes": system["total_y_sram_writes"],
            "max_shared_sram_read_bytes_per_cycle": system["max_shared_sram_read_bytes_per_cycle"],
            "max_shared_sram_write_bytes_per_cycle": system["max_shared_sram_write_bytes_per_cycle"],
            "single_encoder_cycles": system["single_encoder_cycles"],
        },
    }
    element_count_ok = (ffn1["gelu_elements"] == 25344 if rtl_gelu else
                        ffn1["bias_elements"] == 25344 and ffn1["gelu_elements"] == 25344)
    if (zero_mismatches(attention) or zero_mismatches(ffn1)
            or zero_mismatches(ln1) or zero_mismatches(ln2)
            or not element_count_ok or ffn1.get("conversion_errors", 0)
            or ffn1["g_real_blocks"] != 792 or ln1["entry_count"] != 100 or ln2["entry_count"] != 100
            or system["ln1_entries"] != 100 or system["ln2_entries"] != 100
            or system["total_y_sram_writes"] != 800
            or system["max_shared_sram_read_bytes_per_cycle"] > 32
            or system["max_shared_sram_write_bytes_per_cycle"] > 32):
        report["status"] = "FAIL"
    path = RESULT / "independent_numeric_check.json"
    path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print(f"FULL_ENCODER_INDEPENDENT_GOLDEN_{report['status']}")
    return 0 if report["status"] == "PASS" else 2


if __name__ == "__main__":
    raise SystemExit(main())
