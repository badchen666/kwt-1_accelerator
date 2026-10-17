"""Constants shared by the golden model.

These follow ``rtl/`` and ``model/cpp/mxfp8_block_acc_ref.cpp``.
Any change here must also be reflected in the RTL parameters of
``mxfp8_block_acc``, ``wallace_variable_shifter`` and ``mxfp8_fp32_pack``.
"""

# Block size: 32 elements share one E8M0 scale, per OCP MX v1.0.
BLOCK_SIZE: int = 32

# 8 extra fractional bits added before the alignment shift to retain precision
# before the carry-save tree consumes the per-lane products.
GUARD_BITS: int = 8

# Per-lane mantissa width after the leading-1 prepend (4 bits) plus guard.
MANT_EXT_W: int = 8 + GUARD_BITS  # 16

# Per-lane signed mantissa width after sign-extension.
SIGNED_W: int = MANT_EXT_W + 1  # 17

# Width of the 32-element block accumulator (single-block path).
ACC_SUM_W: int = SIGNED_W + 5  # 22

# Bias subtracted from acc_sum_exp:
#   (3 + 7) * 2 + 127 * 2 + 8
# = 20 + 254 + 8 = 282
# Where 3 is the implicit-leading-1 mantissa shift, 7 is the E4M3 bias,
# 127 is the E8M0 bias, 8 is GUARD_BITS.
EXP_OFFSET: int = 282

# Stream accumulator alignment exponent. Block contributions are scaled to
# this base before being fed into the running 64-bit accumulator. Any change
# here must match ``STREAM_COMMON_EXP`` in ``rtl/compat/mxfp8_block_acc.v``.
COMMON_EXP: int = -32

# Width of the running stream accumulator (64-bit signed in carry-save form).
STREAM_ACC_W: int = 64

# Maximum signed integer representable in a STREAM_ACC_W-bit two's complement
# register. Used for stream-acc overflow detection.
STREAM_ACC_MAX: int = (1 << (STREAM_ACC_W - 1)) - 1
STREAM_ACC_MIN: int = -(1 << (STREAM_ACC_W - 1))
