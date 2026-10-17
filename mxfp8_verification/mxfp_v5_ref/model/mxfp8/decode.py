"""E4M3 / E8M0 decoding to match ``rtl/primitives/mxfp8_decode.v``.

Bit-exactness checklist vs. ``rtl/primitives/mxfp8_decode.v``:

- ``sign_calc`` = ``mxfp8_in[7]``.
- ``exp_calc``  = ``exp`` for normals, **1** for subnormals
  (``rtl/primitives/mxfp8_decode.v:25``: ``exp_calc = is_subnormal ? 4'b1 : exp``).
  This deliberately differs from ``model/cpp/mxfp8_block_acc_ref.cpp:58``
  which leaves ``exp_calc = 0`` for subnormals.
- ``mant_calc`` = ``{1, mant3}`` for normals, ``{0, mant3}`` for subnormals.
- ``is_nan``    = ``(exp == 0xF) & (mant == 0x7)``.
- ``is_zero``   = ``(exp == 0) & (mant == 0)``.
- E4M3 has no infinity per the OCP spec.

E8M0 (``decode_e8m0``) is a pure 8-bit exponent with bias 127. The single
NaN encoding is ``0xFF``.
"""

from dataclasses import dataclass

__all__ = ["DecodedFp8", "decode_e4m3", "e4m3_to_float", "decode_e8m0"]


@dataclass(frozen=True)
class DecodedFp8:
    sign: int      # 0 / 1
    exp_calc: int  # 4-bit; subnormal -> 1, normal -> raw exp
    mant_calc: int # 4-bit; {1, mant3} normal, {0, mant3} subnormal
    is_nan: bool
    is_zero: bool


def decode_e4m3(byte: int) -> DecodedFp8:
    """Mirror ``rtl/primitives/mxfp8_decode.v`` for one E4M3 byte."""
    if not 0 <= byte <= 0xFF:
        raise ValueError(f"byte out of range: {byte:#x}")
    sign = (byte >> 7) & 1
    exp = (byte >> 3) & 0xF
    mant = byte & 0x7
    is_subnormal = (exp == 0) and (mant != 0)
    is_nan = (exp == 0xF) and (mant == 0x7)
    is_zero = (exp == 0) and (mant == 0)
    if is_subnormal:
        exp_calc = 1
        mant_calc = mant  # leading 0
    else:
        exp_calc = exp
        mant_calc = 0x8 | mant  # leading 1, even when zero (caller checks is_zero)
    return DecodedFp8(sign=sign, exp_calc=exp_calc, mant_calc=mant_calc,
                      is_nan=is_nan, is_zero=is_zero)


def e4m3_to_float(byte: int) -> float:
    """Convert an E4M3 byte to its mathematical Python float value.

    Useful for debugging and for cross-checking the high-precision reference.
    NaN encoding (0x7F / 0xFF) maps to ``float('nan')``.
    """
    d = decode_e4m3(byte)
    if d.is_nan:
        return float("nan")
    if d.is_zero:
        return -0.0 if d.sign else 0.0
    sign = -1.0 if d.sign else 1.0
    exp = (byte >> 3) & 0xF
    mant3 = byte & 0x7
    if exp == 0:
        # subnormal: value = mant3/8 * 2^(1-7)
        return sign * (mant3 / 8.0) * (2.0 ** (1 - 7))
    # normal: value = (1 + mant3/8) * 2^(exp-7)
    return sign * (1.0 + mant3 / 8.0) * (2.0 ** (exp - 7))


@dataclass(frozen=True)
class DecodedE8M0:
    is_nan: bool
    exp: int  # 0..255 (8-bit unsigned). Raw register value, bias 127.


def decode_e8m0(byte: int) -> DecodedE8M0:
    """Decode an E8M0 scale byte. NaN encoding is 0xFF per OCP MX v1.0."""
    if not 0 <= byte <= 0xFF:
        raise ValueError(f"byte out of range: {byte:#x}")
    return DecodedE8M0(is_nan=(byte == 0xFF), exp=byte)
