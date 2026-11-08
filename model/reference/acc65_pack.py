"""S0 software contract for the MXE 65-bit result output selection."""

from fixed_math import (
    MAX65,
    MIN65,
    check_acc65,
    raw65,
    rne,
    rne_right_unsigned,
    signed65,
)

RESULT_FP32 = 0
RESULT_SOFTMAX_FX16 = 1
QK_FRACTION_BITS = 8
DIRECT_SHIFT = 35 - QK_FRACTION_BITS
FX16_MIN = -(1 << 15)
FX16_MAX = (1 << 15) - 1


def acc65_to_fx16(acc, is_nan=False, is_overflow=False):
    """Return (signed SQ8.8 code, error), without an FP32 intermediate.

    The unrounded magnitude determines the range error. If an in-range positive
    value rounds to +128.0, it saturates to the largest positive SQ8.8 code.
    """
    acc = signed65(acc)
    if is_nan or is_overflow:
        return 0, 1
    if acc == 0:
        return 0, 0
    magnitude = -acc if acc < 0 else acc
    if (acc > 0 and magnitude >= (32768 << DIRECT_SHIFT)) or magnitude > (32768 << DIRECT_SHIFT):
        return 0, 2
    rounded = rne(magnitude, 1 << DIRECT_SHIFT)
    if acc > 0 and rounded > FX16_MAX:
        rounded = FX16_MAX
    code = -rounded if acc < 0 else rounded
    if not FX16_MIN <= code <= FX16_MAX:
        return 0, 2
    return code, 0


def fp32_to_fx16(bits):
    """Independent FP32-input adapter used only for comparison with direct ACC65 input."""
    bits &= 0xFFFFFFFF
    sign = bits >> 31
    exponent = (bits >> 23) & 0xFF
    fraction = bits & 0x7FFFFF
    if exponent == 0xFF:
        return 0, 1
    if exponent == 0:
        return 0, 0
    mantissa = (1 << 23) | fraction
    # raw_QK/8 in SQ8.8 = mantissa * 2^(exponent-127-23-3+8)
    shift = 145 - exponent
    # Compare the exact unrounded value against +/−128 before rounding.
    if shift >= 0:
        out_of_range = mantissa >= (32768 << shift) if not sign else mantissa > (32768 << shift)
    else:
        exact_magnitude = mantissa << (-shift)
        out_of_range = exact_magnitude >= 32768 if not sign else exact_magnitude > 32768
    if out_of_range:
        return 0, 2
    if shift > 63:
        magnitude = 0
    elif shift >= 0:
        magnitude = rne(mantissa, 1 << shift)
    else:
        magnitude = mantissa << (-shift)
    if not sign and magnitude > FX16_MAX:
        magnitude = FX16_MAX
    return (-magnitude if sign else magnitude), 0


def fp32_to_acc65(bits):
    """Convert an FP32 raw QK to the nearest ACC65 value; return ACC and flags."""
    bits &= 0xFFFFFFFF
    sign = bits >> 31
    exponent = (bits >> 23) & 0xFF
    fraction = bits & 0x7FFFFF
    if exponent == 0xFF:
        return 0, 1, 0
    if exponent == 0:
        return 0, 0, 0
    mantissa = (1 << 23) | fraction
    # ACC = raw_QK * 2^32 = mantissa * 2^(exponent-118).
    shift = exponent - 118
    if shift >= 0:
        magnitude = mantissa << shift
    else:
        magnitude = rne(mantissa, 1 << (-shift))
    acc = -magnitude if sign else magnitude
    overflow = int(not MIN65 <= acc <= MAX65)
    if overflow:
        return 0, 0, 1
    return acc, 0, 0


def acc65_to_fp32_bits(acc, is_nan=False, is_overflow=False):
    """Bit-exact normal-range model of the existing mxfp8_fp32_pack contract."""
    acc = signed65(acc)
    sign = int(acc < 0)
    magnitude = -acc if acc < 0 else acc
    if is_nan:
        return 0x7FC00000
    if magnitude == 0:
        return sign << 31
    if is_overflow:
        return (sign << 31) | 0x7F800000
    msb = magnitude.bit_length() - 1
    exponent = -32 + msb
    if exponent > 127:
        return (sign << 31) | 0x7F800000
    if exponent < -126:
        return sign << 31
    significand = (
        rne_right_unsigned(magnitude, msb - 23)
        if msb > 23
        else magnitude << (23 - msb)
    )
    if significand & (1 << 24):
        exponent += 1
        fraction = (significand >> 1) & 0x7FFFFF
    else:
        fraction = significand & 0x7FFFFF
    if exponent > 127:
        return (sign << 31) | 0x7F800000
    return (sign << 31) | ((exponent + 127) << 23) | fraction


def mxe_result_select(acc, result_fmt, is_nan=False, is_overflow=False):
    """Software model of the command-stable MXE output format selection."""
    check_acc65(signed65(acc))
    if result_fmt == RESULT_FP32:
        return {
            "fmt": RESULT_FP32,
            "data": acc65_to_fp32_bits(acc, is_nan, is_overflow),
            "error": 0,
            "width": 32,
        }
    if result_fmt == RESULT_SOFTMAX_FX16:
        code, error = acc65_to_fx16(acc, is_nan, is_overflow)
        return {"fmt": result_fmt, "data": code & 0xFFFF, "error": error, "width": 16}
    raise ValueError(f"unknown result format {result_fmt}")


class OutputModeGuard:
    """S0 protocol model: mode changes are legal only after output drain."""

    def __init__(self):
        self.mode = RESULT_FP32
        self.drained = True

    def start(self, mode):
        if not self.drained:
            return False
        self.mode = mode
        self.drained = False
        return True

    def emit(self, acc, is_nan=False, is_overflow=False):
        if self.drained:
            raise RuntimeError("cannot emit without an active matrix command")
        return mxe_result_select(acc, self.mode, is_nan, is_overflow)

    def drain(self):
        self.drained = True
