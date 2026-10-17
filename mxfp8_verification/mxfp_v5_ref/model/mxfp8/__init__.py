"""MXFP8 bit-accurate golden model and high-precision reference.

The golden mirrors the RTL data path under ``rtl/`` exactly:

- ``decode`` mirrors ``rtl/primitives/mxfp8_decode.v`` (subnormal exp_calc -> 1).
- ``mul`` mirrors ``rtl/primitives/mxfp8_mul.v``.
- ``align`` mirrors the ``rshift_jam_16`` function in ``rtl/compat/mxfp8_block_acc.v``.
- ``block`` and ``stream`` mirror ``rtl/compat/mxfp8_block_acc.v`` USE_ACC path,
  including ``wallace_variable_shifter`` and ``csa5_3_stream_acc`` semantics.
- ``pack`` mirrors ``rtl/finalize/mxfp8_fp32_pack.v`` (RNE).
- ``highprec`` is a Fraction-based exact reference for accuracy reporting.

See docs/golden_model.md for design notes and known divergences vs.
``model/cpp/mxfp8_block_acc_ref.cpp``.
"""

from .consts import (
    BLOCK_SIZE,
    GUARD_BITS,
    MANT_EXT_W,
    SIGNED_W,
    ACC_SUM_W,
    EXP_OFFSET,
    COMMON_EXP,
    STREAM_ACC_W,
)
from .decode import DecodedFp8, decode_e4m3, e4m3_to_float, decode_e8m0
from .mul import MulProd, mul_pair
from .align import rshift_jam_16
from .pack import pack_fp32_rne
from .block import BlockAccResult, run_block, block_partial, shift_block_to_common_rows
from .stream import StreamAccRef
from .highprec import exact_block_value, exact_dot, fp32_bits_to_float, relative_error

__all__ = [
    "BLOCK_SIZE",
    "GUARD_BITS",
    "MANT_EXT_W",
    "SIGNED_W",
    "ACC_SUM_W",
    "EXP_OFFSET",
    "COMMON_EXP",
    "STREAM_ACC_W",
    "DecodedFp8",
    "decode_e4m3",
    "e4m3_to_float",
    "decode_e8m0",
    "MulProd",
    "mul_pair",
    "rshift_jam_16",
    "pack_fp32_rne",
    "BlockAccResult",
    "run_block",
    "block_partial",
    "shift_block_to_common_rows",
    "StreamAccRef",
    "exact_block_value",
    "exact_dot",
    "fp32_bits_to_float",
    "relative_error",
]
