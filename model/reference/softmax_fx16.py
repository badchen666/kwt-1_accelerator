"""Scalar 16-bit fixed-point Softmax and MXFP8 golden model for S0."""

from pathlib import Path

from fixed_math import rne

ROOT = Path(__file__).resolve().parents[1]
QK_F = 8
EXP_F = 15
PROB_F = 15
EXP_ONE = 1 << EXP_F
PROB_ONE = 1 << PROB_F
EXP_CUTOFF = -(16 << QK_F)
EXP_SEGMENT_CODES = 1 << (QK_F - 4)
ORIGINAL_TABLE = tuple(
    int(word, 16) for word in (ROOT / "reference" / "exp_q24.hex").read_text().split()
)
if len(ORIGINAL_TABLE) != 257:
    raise ValueError("the original exp table must contain 257 entries")
EXP_TABLE = tuple(rne(value, 1 << 9) for value in ORIGINAL_TABLE)
assert EXP_TABLE[0] == EXP_ONE
assert all(0 <= value <= 0xFFFF for value in EXP_TABLE)


def exp_fx16(difference):
    """UQ1.15 exp(difference), where difference is SQ8.8 and non-positive."""
    if difference > 0:
        raise ValueError("exp input must be after subtracting the row maximum")
    if difference <= EXP_CUTOFF:
        return 0
    index, fraction = divmod(-difference, EXP_SEGMENT_CODES)
    if index >= 256:
        return 0
    return EXP_TABLE[index] + rne(
        (EXP_TABLE[index + 1] - EXP_TABLE[index]) * fraction,
        EXP_SEGMENT_CODES,
    )


def reciprocal_u53(denominator):
    if denominator <= 0 or denominator > 99 * EXP_ONE:
        raise ValueError(f"invalid exp denominator {denominator}")
    reciprocal = rne(1 << 53, denominator)
    if reciprocal <= 0 or reciprocal.bit_length() > 39:
        raise ValueError("reciprocal exceeds frozen internal range")
    return reciprocal


def normalize_fx16(exp_value, reciprocal):
    probability = rne(exp_value * reciprocal, 1 << 38)
    if not 0 <= probability <= PROB_ONE:
        raise ValueError(f"probability outside UQ1.15: {probability}")
    return probability


def softmax_codes(codes):
    if len(codes) != 99:
        raise ValueError("SM99 requires exactly 99 valid SQ8.8 inputs")
    if any(not -32768 <= value <= 32767 for value in codes):
        raise ValueError("QK code outside signed 16-bit range")
    maximum = max(codes)
    exp_values = [exp_fx16(value - maximum) for value in codes]
    denominator = sum(exp_values)
    reciprocal = reciprocal_u53(denominator)
    probabilities = [normalize_fx16(value, reciprocal) for value in exp_values]
    return {
        "maximum": maximum,
        "exp": exp_values,
        "denominator": denominator,
        "reciprocal": reciprocal,
        "probabilities": probabilities,
    }


def probability_scale(maximum):
    if maximum == 0:
        return 127
    for index in range(17):
        if maximum * 512 <= 448 * (1 << index):
            return 103 + index
    raise ValueError(f"no legal E8M0 scale for probability maximum {maximum}")


def quantize_probability(value, scale):
    """E4M3 encoding of UQ1.15 probability, including project zero 0x80."""
    if not 0 <= value <= PROB_ONE:
        raise ValueError("invalid UQ1.15 probability")
    if value == 0:
        return 0x80
    if not 103 <= scale <= 119:
        return 0x80
    # Keep the same real-valued normalization as the original Q16 contract.
    # Reducing the stored fractional width requires one additional left shift.
    normalized = value << (136 - PROB_F - scale)
    leading = normalized.bit_length() - 1
    if leading < 3:
        return normalized
    rounded = rne(normalized, 1 << (leading - 3))
    exponent = leading - 2
    if rounded == 16:
        rounded = 8
        exponent += 1
    return exponent * 8 + rounded - 8


def quantize_probabilities(probabilities):
    padded = list(probabilities) + [0] * 29
    blocks = []
    for block_index in range(4):
        values = padded[block_index * 32:(block_index + 1) * 32]
        scale = probability_scale(max(values))
        codes = [quantize_probability(value, scale) for value in values]
        blocks.append({"scale": scale, "codes": codes})
    return blocks


def softmax_row(codes):
    result = softmax_codes(codes)
    result["blocks"] = quantize_probabilities(result["probabilities"])
    return result


def write_exp_table(path=None):
    path = path or ROOT / "reference" / "exp_uq15.hex"
    path.write_text("".join(f"{value:04x}\n" for value in EXP_TABLE), encoding="ascii")
    return path
