# coding=utf-8
"""Integer golden for ACC65/Q8.8 FFN1 + bias + LUT GELU + signed MXFP8.

The main contract is fully integer after the MXE raw accumulator:
  ACC65 Q33.32 -> RNE Q8.8 -> Q8.8 bias -> Q8.8 LUT512/Q20 GELU
  -> signed Q8.8 MXFP8 E4M3/E8M0 blocks.

The optional pre-bias mode is used only as an accuracy/area trade-off reference.
"""
from pathlib import Path
import sys

import numba as nb
import numpy as np

PROJECT_ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = PROJECT_ROOT / "model" / "reference"
sys.path.insert(0, str(ARCHIVE))
from kwt_golden import gelu_exact  # noqa: E402

CONTRACT = "FFN256-Q88-ACC65-BIASPOST-GELU512Q20-MXFP8-v1"
GELU_TABLE_PATH = PROJECT_ROOT / "model" / "tables" / "gelu_q20.hex"
GELU_TABLE = np.array([
    value - (1 << 25) if value & (1 << 24) else value
    for value in (int(text, 16) for text in GELU_TABLE_PATH.read_text().split())
], dtype=np.int64)
assert GELU_TABLE.shape == (513,)


def rne_ref(value, shift):
    value = int(value)
    if shift == 0:
        return value
    sign = -1 if value < 0 else 1
    quotient, remainder = divmod(abs(value), 1 << shift)
    if 2 * remainder > (1 << shift) or (2 * remainder == (1 << shift) and quotient & 1):
        quotient += 1
    return sign * quotient


def quantize_q88_float(values):
    codes = np.rint(np.asarray(values, dtype=np.float64) * 256.0).astype(np.int64)
    if np.any(codes < -32768) or np.any(codes > 32767):
        raise ValueError("Q8.8 input range")
    return codes.astype(np.int16)


def acc65_to_q88_ref(raw, nan=False, overflow=False):
    raw = int(raw)
    if nan or overflow:
        return 0, 1
    sign = -1 if raw < 0 else 1
    magnitude = abs(raw)
    limit = 32768 << 24
    if (sign < 0 and magnitude > limit) or (sign > 0 and magnitude >= limit):
        return 0, 2
    if magnitude == 0:
        return 0, 0
    rounded = rne_ref(magnitude, 24)
    if sign > 0 and rounded == 32768:
        rounded = 32767
    code = sign * rounded
    if not -32768 <= code <= 32767:
        return 0, 2
    return code, 0


def gelu_q88_ref(value):
    value = int(value)
    if not -32768 <= value <= 32767:
        raise ValueError("GELU Q8.8 input range")
    if value >= 2048:
        return value
    if value <= -2048:
        return 0
    offset = value + 2048
    index = min(offset >> 3, 511)
    fraction = offset - (index << 3)
    y20 = int(GELU_TABLE[index]) + rne_ref(
        (int(GELU_TABLE[index + 1]) - int(GELU_TABLE[index])) * fraction, 3)
    return rne_ref(y20, 12)


def signed_scale_ref(maximum):
    maximum = int(maximum)
    if not 0 <= maximum <= 32768:
        raise ValueError("signed Q8.8 maximum range")
    if maximum == 0:
        return 127
    for index in range(25):
        if (maximum << 16) <= (448 << index):
            return 103 + index
    raise AssertionError("signed Q8.8 scale")


def signed_e4m3_ref(value, scale):
    value = int(value)
    if not -32768 <= value <= 32767:
        raise ValueError("signed Q8.8 value range")
    if value == 0 or not 103 <= scale <= 127:
        return 0x80
    sign = 0x80 if value < 0 else 0
    normalized = abs(value) << (128 - scale)
    leading = normalized.bit_length() - 1
    if leading < 3:
        return sign | normalized
    shift = leading - 3
    quotient = normalized >> shift
    remainder = normalized & ((1 << shift) - 1) if shift else 0
    half = 1 << (shift - 1) if shift else 0
    rounded = quotient + int(shift > 0 and
                             (remainder > half or (remainder == half and quotient & 1)))
    exponent = leading - 2
    if rounded == 16:
        rounded = 8
        exponent += 1
    return sign | ((exponent * 8 + rounded - 8) & 0xFF)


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


@nb.njit(parallel=True, cache=True)
def _acc65_to_q88_numba(raw, nan, overflow):
    flat = raw.reshape(-1)
    nan_flat = nan.reshape(-1)
    ovf_flat = overflow.reshape(-1)
    output = np.zeros(flat.size, dtype=np.int16)
    errors = np.zeros(flat.size, dtype=np.uint8)
    limit = np.int64(32768) << 24
    for index in nb.prange(flat.size):
        acc = flat[index]
        if nan_flat[index] or ovf_flat[index]:
            errors[index] = 1
            continue
        sign = -1 if acc < 0 else 1
        magnitude = -acc if acc < 0 else acc
        if (sign < 0 and magnitude > limit) or (sign > 0 and magnitude >= limit):
            errors[index] = 2
            continue
        if magnitude == 0:
            continue
        rounded = _rne_numba(magnitude, 24)
        if sign > 0 and rounded == 32768:
            rounded = 32767
        code = sign * rounded
        if code < -32768 or code > 32767:
            errors[index] = 2
        else:
            output[index] = code
    return output.reshape(raw.shape), errors.reshape(raw.shape)


@nb.njit(parallel=True, cache=True)
def _gelu_q88_numba(values, table):
    flat = values.reshape(-1)
    output = np.empty(flat.size, dtype=np.int16)
    for index in nb.prange(flat.size):
        value = flat[index]
        if value >= 2048:
            output[index] = value
            continue
        if value <= -2048:
            output[index] = 0
            continue
        offset = value + 2048
        knot = min(offset >> 3, 511)
        fraction = offset - (knot << 3)
        delta = table[knot + 1] - table[knot]
        y20 = table[knot] + _rne_numba(delta * fraction, 3)
        output[index] = _rne_numba(y20, 12)
    return output.reshape(values.shape)


@nb.njit(parallel=True, cache=True)
def _signed_mxfp8_numba(values):
    blocks = values.reshape(-1, 8, 32)
    codes = np.empty(blocks.shape, dtype=np.uint8)
    scales = np.empty(blocks.shape[:2], dtype=np.uint8)
    for row in nb.prange(blocks.shape[0]):
        for block in range(8):
            maximum = np.int64(0)
            for element in range(32):
                # Keep the pure-Python fallback identical to Numba's int64
                # accumulator.  A NumPy int16 here would overflow at << 16.
                value = int(blocks[row, block, element])
                magnitude = -value if value < 0 else value
                if magnitude > maximum:
                    maximum = magnitude
            scale = 127
            if maximum != 0:
                for index in range(25):
                    if (maximum << 16) <= (np.int64(448) << index):
                        scale = 103 + index
                        break
            scales[row, block] = scale
            for element in range(32):
                value = int(blocks[row, block, element])
                if value == 0:
                    codes[row, block, element] = 0x80
                    continue
                sign = 0x80 if value < 0 else 0
                magnitude = -value if value < 0 else value
                normalized = magnitude << (128 - scale)
                leading = 0
                temporary = normalized
                while temporary > 1:
                    temporary >>= 1
                    leading += 1
                if leading < 3:
                    codes[row, block, element] = sign | normalized
                    continue
                shift = leading - 3
                quotient = normalized >> shift
                remainder = normalized & ((np.int64(1) << shift) - 1) if shift else 0
                half = np.int64(1) << (shift - 1) if shift else 0
                rounded = quotient
                if shift > 0 and (remainder > half or (remainder == half and (quotient & 1))):
                    rounded += 1
                exponent = leading - 2
                if rounded == 16:
                    rounded = 8
                    exponent += 1
                codes[row, block, element] = sign | ((exponent * 8 + rounded - 8) & 0xFF)
    return codes, scales


def signed_mxfp8(values):
    values = np.asarray(values, dtype=np.int16)
    if values.shape[-1] != 256:
        raise ValueError("signed FFN MXFP8 expects 256 columns")
    return _signed_mxfp8_numba(values)


def ffn1_q88(raw, nan, overflow, bias_float, bias_mode="post", collect_stats=False):
    """Return Q8.8 GELU, MXFP8 blocks and numerical statistics."""
    if bias_mode not in ("post", "pre"):
        raise ValueError("bias_mode must be post or pre")
    bias = quantize_q88_float(bias_float)
    bias_rows = np.broadcast_to(bias, raw.shape)
    if bias_mode == "pre":
        adjusted = raw.astype(np.int64) + (bias_rows.astype(np.int64) << 24)
        hidden, errors = _acc65_to_q88_numba(adjusted, nan, overflow)
    else:
        hidden, errors = _acc65_to_q88_numba(raw, nan, overflow)
        summed = hidden.astype(np.int32) + bias_rows.astype(np.int32)
        bias_errors = (summed < -32768) | (summed > 32767)
        errors = np.where(bias_errors, np.uint8(2), errors).astype(np.uint8)
        hidden = np.clip(summed, -32768, 32767).astype(np.int16)
    if np.any(errors):
        location = np.argwhere(errors != 0)[0]
        raise FloatingPointError(
            f"FFN1 Q8.8 conversion error {int(errors[tuple(location)])} at {location.tolist()}")
    activated = _gelu_q88_numba(hidden, GELU_TABLE)
    codes, scales = signed_mxfp8(activated)
    stats = {
        "bias_mode": bias_mode,
        "elements": int(raw.size),
        "conversion_errors": int(np.count_nonzero(errors)),
        "input_min": float(hidden.min() / 256.0),
        "input_max": float(hidden.max() / 256.0),
        "output_min": float(activated.min() / 256.0),
        "output_max": float(activated.max() / 256.0),
        "positive_tail_elements": int(np.count_nonzero(hidden >= 2048)),
        "negative_tail_elements": int(np.count_nonzero(hidden <= -2048)),
    }
    if collect_stats:
        reference = gelu_exact(hidden.astype(np.float64) / 256.0)
        actual = activated.astype(np.float64) / 256.0
        error = np.abs(actual - reference)
        stats.update({
            "max_abs_gelu_error_same_q88_input": float(error.max()),
            "mean_abs_gelu_error_same_q88_input": float(error.mean()),
            "max_row_l1_gelu_error_same_q88_input": float(error.sum(axis=-1).max()),
        })
    return activated, codes, scales, stats


def self_test():
    directed = [0, 1, -1, 1 << 23, -(1 << 23), (1 << 24) - 1,
                -((1 << 24) - 1), 3 << 23, -(3 << 23), 32767 << 24,
                -32768 << 24, 32768 << 24, -(32769 << 24)]
    raw = np.array(directed, dtype=np.int64).reshape(1, -1)
    nan = np.zeros(raw.shape, dtype=np.bool_)
    ovf = np.zeros(raw.shape, dtype=np.bool_)
    actual, errors = _acc65_to_q88_numba(raw, nan, ovf)
    expected = [acc65_to_q88_ref(value) for value in directed]
    assert [int(value) for value in actual.ravel()] == [item[0] for item in expected]
    assert [int(value) for value in errors.ravel()] == [item[1] for item in expected]

    values = np.arange(-32768, 32768, dtype=np.int16).reshape(256, 256)
    fast = _gelu_q88_numba(values, GELU_TABLE)
    expected_gelu = np.array([gelu_q88_ref(value) for value in values.ravel()],
                             dtype=np.int16).reshape(values.shape)
    gelu_mismatches = int(np.count_nonzero(fast != expected_gelu))
    assert gelu_mismatches == 0

    quant_values = (np.arange(-512, 512, dtype=np.int32).reshape(4, 256) * 17).astype(np.int16)
    codes, scales = signed_mxfp8(quant_values)
    for row in range(4):
        for block in range(8):
            values32 = quant_values[row, block * 32:(block + 1) * 32]
            maximum = max(abs(int(value)) for value in values32)
            scale = signed_scale_ref(maximum)
            assert int(scales[row, block]) == scale
            expected_codes = [signed_e4m3_ref(value, scale) for value in values32]
            assert [int(value) for value in codes[row, block]] == expected_codes
    return {
        "status": "PASS", "contract": CONTRACT,
        "acc65_directed_cases": len(directed),
        "gelu_exhaustive_q88_codes": int(values.size),
        "gelu_scalar_numba_mismatches": gelu_mismatches,
        "signed_mxfp8_blocks_checked": 16,
        "gelu_table_entries": int(GELU_TABLE.size),
        "gelu_table_sha256": __import__("hashlib").sha256(GELU_TABLE_PATH.read_bytes()).hexdigest(),
    }
