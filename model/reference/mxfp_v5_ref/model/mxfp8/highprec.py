"""Exact-arithmetic reference using ``fractions.Fraction``.

This is the ``ground truth`` for accuracy reporting (see Problem.md
section III). It performs the OCP MX dot product with no rounding error
and exposes ``relative_error`` for comparison against an FP32 hardware
result.
"""

from fractions import Fraction
import math
import struct
from typing import Iterable, Sequence

from .decode import decode_e4m3, decode_e8m0


__all__ = ["exact_block_value", "exact_dot", "fp32_bits_to_float", "relative_error"]


def _e4m3_byte_to_fraction(byte: int) -> Fraction:
    """Exact rational value of an E4M3 byte. NaN raises ValueError."""
    d = decode_e4m3(byte)
    if d.is_nan:
        raise ValueError(f"NaN E4M3 byte 0x{byte:02x} has no rational value")
    if d.is_zero:
        return Fraction(0)
    sign = -1 if d.sign else 1
    exp = (byte >> 3) & 0xF
    mant3 = byte & 0x7
    if exp == 0:
        # subnormal: sign * mant3/8 * 2^(1-7) = sign * mant3 * 2^(-9)
        return sign * Fraction(mant3) * Fraction(1, 1 << 9)
    # normal: sign * (1 + mant3/8) * 2^(exp - 7)
    base = (8 + mant3)
    if exp >= 10:
        return sign * Fraction(base * (1 << (exp - 10)))
    return sign * Fraction(base, 1 << (10 - exp))


def _e8m0_byte_to_fraction(byte: int) -> Fraction:
    """Exact rational value of an E8M0 scale byte. NaN raises ValueError."""
    d = decode_e8m0(byte)
    if d.is_nan:
        raise ValueError(f"NaN E8M0 byte 0x{byte:02x} has no rational value")
    # value = 2^(byte - 127)
    if byte >= 127:
        return Fraction(1 << (byte - 127))
    return Fraction(1, 1 << (127 - byte))


def exact_block_value(a_bytes: Sequence[int], scale_a: int,
                      b_bytes: Sequence[int], scale_b: int) -> Fraction:
    """Mathematical value of one MX block (no rounding error).

    NaN element propagates as math.nan via ``relative_error``; here NaN inputs
    cause a ValueError since Fraction can't carry NaN. Use
    :func:`exact_dot` to handle NaN-aware multi-block streams instead.
    """
    if len(a_bytes) != len(b_bytes):
        raise ValueError("block lengths differ")
    sa = _e8m0_byte_to_fraction(scale_a)
    sb = _e8m0_byte_to_fraction(scale_b)
    inner = Fraction(0)
    for av, bv in zip(a_bytes, b_bytes):
        inner += _e4m3_byte_to_fraction(av) * _e4m3_byte_to_fraction(bv)
    return sa * sb * inner


def exact_dot(blocks: Iterable[tuple]) -> "Fraction | float":
    """Exact dot product over a sequence of (a_bytes, scale_a, b_bytes, scale_b).

    Returns NaN (float) if any block contains a NaN element or NaN scale,
    matching OCP MX expectation that any NaN propagates.
    """
    total = Fraction(0)
    for (a, sa, b, sb) in blocks:
        try:
            total += exact_block_value(a, sa, b, sb)
        except ValueError:
            return math.nan
    return total


def fp32_bits_to_float(bits: int) -> float:
    """Reinterpret a 32-bit pattern as IEEE 754 binary32."""
    if not 0 <= bits <= 0xFFFFFFFF:
        raise ValueError(f"bits must fit in 32 bits, got {bits:#x}")
    return struct.unpack(">f", struct.pack(">I", bits))[0]


def relative_error(rtl_fp32_bits: int, exact_value) -> float:
    """Compute |fp32(rtl) - exact| / |exact|.

    Edge cases:
    - exact == 0 and rtl == 0: returns 0.0.
    - exact == 0 and rtl != 0: returns math.inf.
    - rtl is NaN: returns math.nan.
    - exact is float NaN (NaN propagation in stream): returns math.nan.
    - rtl is +/-inf: returns math.inf (catastrophic over/underflow).
    """
    rtl_value = fp32_bits_to_float(rtl_fp32_bits)
    if math.isnan(rtl_value):
        return math.nan
    if isinstance(exact_value, float) and math.isnan(exact_value):
        return math.nan
    if math.isinf(rtl_value):
        return math.inf
    if exact_value == 0:
        return 0.0 if rtl_value == 0 else math.inf
    diff = Fraction(rtl_value) - Fraction(exact_value)
    return float(abs(diff)) / float(abs(exact_value))
