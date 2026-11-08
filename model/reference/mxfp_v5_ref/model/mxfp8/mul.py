"""E4M3 multiplication, mirroring ``rtl/primitives/mxfp8_mul.v`` exactly.

The RTL multiplier does NOT clear ``mant_out`` for NaN operands - only for
zero operands. Sign is XORed unconditionally. ``is_nan_out`` simply ORs the
two ``is_nan`` flags.
"""

from dataclasses import dataclass
from .decode import DecodedFp8

__all__ = ["MulProd", "mul_pair"]


@dataclass(frozen=True)
class MulProd:
    sign: int       # 1-bit
    exp: int        # 5-bit  (exp_a + exp_b, 4-bit + 4-bit)
    mant: int       # 8-bit  (mant_a * mant_b, 4-bit * 4-bit)
    is_nan: bool
    is_zero: bool


def mul_pair(a: DecodedFp8, b: DecodedFp8) -> MulProd:
    """One E4M3 multiplication, bit-identical to ``mxfp8_mul``."""
    is_zero = a.is_zero or b.is_zero
    is_nan = a.is_nan or b.is_nan
    sign = a.sign ^ b.sign
    exp = (a.exp_calc + b.exp_calc) & 0x1F  # 5-bit
    if is_zero:
        mant = 0
    else:
        mant = (a.mant_calc * b.mant_calc) & 0xFF  # 8-bit (4*4)
    return MulProd(sign=sign, exp=exp, mant=mant, is_nan=is_nan, is_zero=is_zero)
