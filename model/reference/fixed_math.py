"""Exact integer helpers shared by the S0 scalar and vector models."""

MASK65 = (1 << 65) - 1
MIN65 = -(1 << 64)
MAX65 = (1 << 64) - 1


def rne(numerator, denominator):
    """Signed round-to-nearest-even, with ties selected on the magnitude."""
    if denominator <= 0:
        raise ValueError("denominator must be positive")
    sign = -1 if numerator < 0 else 1
    quotient, remainder = divmod(abs(numerator), denominator)
    quotient += int(
        2 * remainder > denominator
        or (2 * remainder == denominator and (quotient & 1))
    )
    return sign * quotient


def rne_right_signed(value, shift):
    if shift < 0:
        return value << (-shift)
    if shift == 0:
        return value
    return rne(value, 1 << shift)


def rne_right_unsigned(value, shift):
    if value < 0:
        raise ValueError("unsigned RNE received a negative value")
    if shift < 0:
        return value << (-shift)
    if shift == 0:
        return value
    return rne(value, 1 << shift)


def signed65(value):
    value &= MASK65
    return value - (1 << 65) if value & (1 << 64) else value


def raw65(value):
    return signed65(value) & MASK65


def check_acc65(value):
    if not MIN65 <= value <= MAX65:
        raise ValueError(f"accumulator outside signed 65-bit range: {value}")
    return value


def fp32_bits(value):
    import struct
    return struct.unpack(">I", struct.pack(">f", value))[0]


def fp32_value(bits):
    import struct
    return struct.unpack(">f", struct.pack(">I", bits & 0xFFFFFFFF))[0]
