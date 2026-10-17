"""FP32 RNE packing, mirroring ``rtl/finalize/mxfp8_fp32_pack.v``.

Inputs:
  - ``is_nan``               : sticky NaN flag from the data path
  - ``is_overflow``          : sticky overflow flag (variable shifter and stream-acc)
  - ``acc_sum``              : signed integer at base ``COMMON_EXP``
                                (``INT_W+1``-bit, top bit is the sign)
  - ``leading_zero_count``   : leading-zero count of |acc_sum|. The RTL
                                generates this with an LZA + correction;
                                the correction guarantees a real LZC, so
                                we just compute the real LZC here.
  - ``int_w``                : width of the signed datapath (RTL: 64)
  - ``common_exp``           : alignment exponent (RTL: -32)

Output is the 32-bit IEEE 754 binary32 pattern (an int 0..2**32-1).

Special cases follow the RTL:
- NaN  -> 0x7FC00000 (positive quiet NaN, RTL drops sign).
- abs == 0 or LZC == INT_W+1 -> {sign, 31'd0}.
- is_overflow -> {sign, infinity}.
- Otherwise: normalize, round-to-nearest-even, handle subnormal.
"""

__all__ = ["pack_fp32_rne"]


def _round_to_24(value: int, rshift: int, ext_w: int) -> int:
    """Mirror the ``round_to_24`` function from ``mxfp8_fp32_pack.v``.

    ``ext_w`` is ``INT_W + 1``. Returns a 25-bit unsigned int.
    """
    if rshift <= 0:
        lshift = -rshift
        shifted = (value << lshift) & ((1 << ext_w) - 1)
        return shifted & ((1 << 25) - 1)

    if rshift < ext_w:
        shifted = value >> rshift
    else:
        shifted = 0
    rounded = shifted & ((1 << 25) - 1)

    if rshift <= ext_w:
        guard_bit = (value >> (rshift - 1)) & 1
    else:
        guard_bit = 0

    sticky = 0
    for idx in range(ext_w):
        if idx < (rshift - 1):
            if (value >> idx) & 1:
                sticky = 1
                break

    if guard_bit and (sticky or (rounded & 1)):
        rounded += 1
    return rounded & ((1 << 26) - 1)  # may briefly carry into bit 25


def pack_fp32_rne(*, is_nan: bool, is_overflow: bool, acc_sum: int,
                  int_w: int = 64, common_exp: int = -32) -> int:
    """Pack the wide signed accumulator to a 32-bit FP32 pattern with RNE."""
    sign_mask = 1 << int_w
    ext_w = int_w + 1

    if is_nan:
        return 0x7FC00000

    sign_bit = 1 if (acc_sum < 0) else 0
    acc_abs = -acc_sum if acc_sum < 0 else acc_sum
    if acc_abs == 0:
        return (sign_bit << 31)
    if is_overflow:
        return (sign_bit << 31) | 0x7F800000

    # Real leading-zero count of acc_abs in an ext_w-bit register.
    # ext_w = int_w + 1, MSB is the sign bit (which we have already dropped
    # via sign+abs). The RTL parameter ``DATA_MSB_POS`` = INT_W - 1.
    msb_pos = acc_abs.bit_length() - 1  # 0-based bit index of top set bit
    if msb_pos < 0 or msb_pos >= int_w:
        # If msb_pos == int_w it means abs hit the sign bit, which shouldn't
        # occur for a properly-bounded signed accumulator. Treat as overflow.
        if msb_pos >= int_w:
            return (sign_bit << 31) | 0x7F800000
        return sign_bit << 31

    fp32_exp_unbiased = common_exp + msb_pos
    if fp32_exp_unbiased > 127:
        return (sign_bit << 31) | 0x7F800000

    if fp32_exp_unbiased >= -126:
        # Normal range.
        norm_shift = msb_pos - 23
        sig25 = _round_to_24(acc_abs, norm_shift, ext_w)
        if (sig25 >> 24) & 1:
            # Rounding produced a carry into bit 24: bump exp, drop LSB.
            fp32_exp_rounded = fp32_exp_unbiased + 1
            frac = (sig25 >> 1) & 0x7FFFFF
        else:
            fp32_exp_rounded = fp32_exp_unbiased
            frac = sig25 & 0x7FFFFF
        if fp32_exp_rounded > 127:
            return (sign_bit << 31) | 0x7F800000
        exp_field = (fp32_exp_rounded + 127) & 0xFF
        return (sign_bit << 31) | (exp_field << 23) | frac

    # Subnormal range. With COMMON_EXP=-32, this branch is unreachable for
    # any normal data path (msb_pos < -94 would be needed). Implemented for
    # completeness so the golden survives parameter changes.
    sub_shift = -(common_exp + 149)
    sub_sig25 = _round_to_24(acc_abs, sub_shift, ext_w)
    if (sub_sig25 >> 23) & 1:
        return (sign_bit << 31) | (1 << 23)  # smallest normal
    if (sub_sig25 & 0x7FFFFF) == 0:
        return sign_bit << 31
    return (sign_bit << 31) | (sub_sig25 & 0x7FFFFF)
