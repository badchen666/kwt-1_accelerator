"""Single-block dot product, mirroring ``rtl/compat/mxfp8_block_acc.v``.

Pipeline this models (USE_ACC path):

  decode 32 E4M3 bytes (A, B)
  -> per-lane mul (sign, exp_5b, mant_8b, is_zero, is_nan)
  -> exp_prod_reg = (is_zero | is_nan) ? 0 : exp_5b
  -> mant_prod_reg = (is_zero | is_nan) ? 0 : mant_8b
  -> max_exp = max(exp_prod_reg)
  -> per-lane: shift_amt = max_exp - exp_prod_reg
               extend_mant = mant_prod_reg << GUARD_BITS  (8 bits to 16 bits)
               aligned     = rshift_jam_16(extend_mant, shift_amt)
               signed_val  = sign ? -aligned : aligned   (17-bit signed)
  -> block_sum = sum of 32 signed_val          (22-bit signed)
  -> acc_sum_exp = max_exp + scale_a + scale_b - 282
  -> block_has_nan = OR of per-lane is_nan and E8M0 scale NaN

For the stream-acc path used by USE_ACC, the integer ``block_sum`` and the
exponent ``acc_sum_exp`` are then handed to the variable shifter; this
module returns ``BlockAccResult`` carrying both the per-block intermediates
and the FP32 pattern that ``mxfp8_fp32_pack`` would emit if this single
block were the entire stream (i.e. last_in fires after exactly one block).

For multi-block streaming, use ``StreamAccRef`` from ``stream.py``.
"""

from dataclasses import dataclass
from typing import Iterable, List

from .consts import (
    BLOCK_SIZE,
    GUARD_BITS,
    EXP_OFFSET,
    COMMON_EXP,
    STREAM_ACC_W,
    STREAM_ACC_MAX,
    STREAM_ACC_MIN,
)
from .decode import decode_e4m3, decode_e8m0
from .mul import mul_pair
from .align import rshift_jam_16, rshift_jam_general
from .pack import pack_fp32_rne

__all__ = [
    "BlockPartial", "BlockAccResult", "block_partial", "scale_block_to_common",
    "shift_block_to_common_rows", "run_block",
]


def _mask(width: int) -> int:
    return (1 << width) - 1


def _bits_to_signed(value: int, width: int) -> int:
    value &= _mask(width)
    sign = 1 << (width - 1)
    return value - (1 << width) if value & sign else value


def _signed_to_bits(value: int, width: int) -> int:
    return value & _mask(width)


def _csa3_2_rows(a: int, b: int, c: int, width: int):
    mask = _mask(width)
    sum_row = (a ^ b ^ c) & mask
    carry_raw = ((a & b) | (a & c) | (b & c)) & mask
    return sum_row, (carry_raw << 1) & mask


def _csa5_3_rows(a: int, b: int, c: int, d: int, e: int, width: int):
    mask = _mask(width)
    sum_row = (a ^ b ^ c ^ d ^ e) & mask
    carry0_raw = (
        (a & b) | (a & c) | (a & d) | (a & e)
        | (b & c) | (b & d) | (b & e)
        | (c & d) | (c & e) | (d & e)
    ) & mask
    carry1_raw = (
        (a & b & c & d) | (a & b & c & e) | (a & b & d & e)
        | (a & c & d & e) | (b & c & d & e)
    ) & mask
    return sum_row, (carry0_raw << 1) & mask, (carry1_raw << 1) & mask


def _wallace_tree_rows_legacy_5_3(values: List[int]):
    """Return rows from the pre-v3.4 mixed 5:3/3:2 compressor topology."""
    width = 23
    zero = 0
    rows = [_signed_to_bits(v, width) for v in values]

    l0_left_a = _csa5_3_rows(rows[0], rows[1], rows[2], rows[3], rows[4], width)
    l0_left_b = _csa5_3_rows(rows[5], rows[6], rows[7], rows[8], rows[9], width)
    l0_left_c = _csa3_2_rows(rows[10], rows[11], rows[12], width)
    l0_mid_a = _csa5_3_rows(rows[13], rows[14], rows[15], rows[16], rows[17], width)
    l0_mid_b = _csa5_3_rows(rows[18], rows[19], rows[20], rows[21], rows[22], width)
    l0_mid_c = _csa3_2_rows(rows[23], rows[24], rows[25], width)
    l0_right_a = _csa3_2_rows(rows[26], rows[27], rows[28], width)
    l0_right_b = _csa3_2_rows(rows[29], rows[30], rows[31], width)

    l1_left_d = _csa3_2_rows(*l0_left_a, width)
    l1_left_e = _csa5_3_rows(l0_left_b[0], l0_left_b[1], l0_left_b[2],
                             l0_left_c[0], l0_left_c[1], width)
    l1_mid_d = _csa3_2_rows(*l0_mid_a, width)
    l1_mid_e = _csa5_3_rows(l0_mid_b[0], l0_mid_b[1], l0_mid_b[2],
                            l0_mid_c[0], l0_mid_c[1], width)
    l1_right_c = _csa5_3_rows(l0_right_a[0], l0_right_a[1],
                              l0_right_b[0], l0_right_b[1], zero, width)

    l2_left_f = _csa5_3_rows(l1_left_d[0], l1_left_d[1],
                             l1_left_e[0], l1_left_e[1], l1_left_e[2], width)
    l2_mid_f = _csa5_3_rows(l1_mid_d[0], l1_mid_d[1],
                            l1_mid_e[0], l1_mid_e[1], l1_mid_e[2], width)
    l2_right_d = _csa3_2_rows(*l1_right_c, width)

    l3_merge_left = _csa3_2_rows(*l2_left_f, width)
    l3_merge_mid = _csa5_3_rows(l2_mid_f[0], l2_mid_f[1], l2_mid_f[2],
                                l2_right_d[0], l2_right_d[1], width)
    l4_merge2 = _csa5_3_rows(l3_merge_left[0], l3_merge_left[1],
                             l3_merge_mid[0], l3_merge_mid[1], l3_merge_mid[2], width)
    return _csa3_2_rows(*l4_merge2, width)


def _wallace_tree_rows(values: List[int]):
    """Mirror the canonical V4 W3 32->4->2 carry-save topology.

    Compressor trees preserve the block CPA value modulo 2**23, but their
    final row encoding is not unique. The bit-accurate model retains the W3
    rows at the Scope A boundary; Scope B must canonicalize their modulo sum
    before sign extension or shifting.
    """
    width = 23
    rows = [_signed_to_bits(v, width) for v in values]

    stage_a: List[int] = []
    for index in range(10):
        stage_a.extend(_csa3_2_rows(*rows[3*index:3*index+3], width))
    stage_a.extend(rows[30:32])

    stage_b: List[int] = []
    for index in range(7):
        stage_b.extend(_csa3_2_rows(*stage_a[3*index:3*index+3], width))
    stage_b.append(stage_a[21])

    stage_c: List[int] = []
    for index in range(5):
        stage_c.extend(_csa3_2_rows(*stage_b[3*index:3*index+3], width))

    stage_d: List[int] = []
    for index in range(3):
        stage_d.extend(_csa3_2_rows(*stage_c[3*index:3*index+3], width))
    stage_d.append(stage_c[9])

    stage_e = [
        *_csa3_2_rows(*stage_d[0:3], width),
        *_csa3_2_rows(*stage_d[3:6], width),
        stage_d[6],
    ]
    stage_f = [
        *_csa3_2_rows(*stage_e[0:3], width),
        stage_e[3],
        stage_e[4],
    ]
    stage_g = _csa3_2_rows(*stage_f[0:3], width)
    return _csa3_2_rows(stage_g[0], stage_g[1], stage_f[3], width)


@dataclass(frozen=True)
class BlockPartial:
    """Per-block intermediates after the Wallace tree, before the variable shifter."""
    block_sum: int        # CPA of the 23-bit signed Wallace sum/carry rows
    acc_sum_exp: int      # max_exp + scale_a + scale_b - 282 (signed)
    block_has_nan: bool
    sum_row: int          # 23-bit Wallace sum row, as RTL bits
    carry_row: int        # 23-bit Wallace carry row, as RTL bits


@dataclass(frozen=True)
class BlockAccResult:
    """Per-block snapshot used by single-block tests and by precision flows."""
    block_sum: int          # 22-bit signed (post Wallace tree)
    acc_sum_exp: int        # signed exponent of block_sum
    scaled_value: int       # block_sum scaled to COMMON_EXP base, 64-bit signed
    overflow_left: bool     # variable shifter left-shift overflow
    underflow_right: bool   # variable shifter right-shift drop of non-zero bits
    has_nan: bool           # block-level OR of per-lane nan
    fp32_bits: int          # what mxfp8_fp32_pack would emit if last_in fired now


def _block_sum_and_exp(a_bytes: List[int],
                       scale_a: int,
                       b_bytes: List[int],
                       scale_b: int) -> BlockPartial:
    if len(a_bytes) != BLOCK_SIZE or len(b_bytes) != BLOCK_SIZE:
        raise ValueError(f"block must have {BLOCK_SIZE} elements, "
                         f"got len(a)={len(a_bytes)} len(b)={len(b_bytes)}")
    if not 0 <= scale_a <= 0xFF or not 0 <= scale_b <= 0xFF:
        raise ValueError("scale must fit in 8 bits")

    exp_prod_reg = [0] * BLOCK_SIZE
    mant_prod_reg = [0] * BLOCK_SIZE
    sign_prod = [0] * BLOCK_SIZE
    block_has_nan = decode_e8m0(scale_a).is_nan or decode_e8m0(scale_b).is_nan

    for i in range(BLOCK_SIZE):
        da = decode_e4m3(a_bytes[i])
        db = decode_e4m3(b_bytes[i])
        m = mul_pair(da, db)
        block_has_nan = block_has_nan or m.is_nan
        if m.is_zero or m.is_nan:
            exp_prod_reg[i] = 0
            mant_prod_reg[i] = 0
        else:
            exp_prod_reg[i] = m.exp
            mant_prod_reg[i] = m.mant
        sign_prod[i] = m.sign

    max_exp = max(exp_prod_reg)

    signed_values: List[int] = []
    for i in range(BLOCK_SIZE):
        shamt = max_exp - exp_prod_reg[i]
        extend = (mant_prod_reg[i] & 0xFF) << GUARD_BITS  # 16-bit
        aligned = rshift_jam_16(extend, shamt)            # 16-bit
        signed_values.append(-aligned if sign_prod[i] else aligned)

    block_sum = sum(signed_values)
    sum_row, carry_row = _wallace_tree_rows(signed_values)
    acc_sum_exp = max_exp + scale_a + scale_b - EXP_OFFSET
    return BlockPartial(block_sum=block_sum,
                        acc_sum_exp=acc_sum_exp,
                        block_has_nan=block_has_nan,
                        sum_row=sum_row,
                        carry_row=carry_row)


def block_partial(a_bytes: Iterable[int],
                  scale_a: int,
                  b_bytes: Iterable[int],
                  scale_b: int) -> BlockPartial:
    """Compute the post-Wallace-tree intermediates for one block."""
    return _block_sum_and_exp(list(a_bytes), scale_a, list(b_bytes), scale_b)


def scale_block_to_common(part: BlockPartial,
                          common_exp: int = COMMON_EXP,
                          stream_w: int = STREAM_ACC_W):
    """Scale ``block_sum`` by 2^(acc_sum_exp - common_exp).

    Mirrors ``wallace_variable_shifter`` in functional terms only -
    the carry-save details are flattened to a plain Python integer
    (the math is equivalent to the CPA of (sum, carry)).

    Returns ``(scaled_value, overflow_left, underflow_right)``.

    Bit-exactness vs. the RTL:
    - Left shift: produces the exact mathematical product as a Python int;
      ``overflow_left`` is set when ``exp_diff > stream_w - 23`` to mirror
      ``left_overflow = left_shift > (OUT_W - IN_W)`` in the RTL. When
      overflow fires, the RTL clears sum_out / carry_out, so we return 0.
    - Right shift: jam-style sticky on the absolute value, then re-sign.
      ``underflow_right`` mirrors ``right_underflow`` (bits dropped were
      non-zero).
    """
    block_sum = part.block_sum
    exp_diff = part.acc_sum_exp - common_exp

    if exp_diff >= 0:
        left_shift = exp_diff
        # The RTL bound: left_shift > (OUT_W - IN_W) where IN_W=23, OUT_W=64.
        if left_shift > (stream_w - 23):
            return 0, True, False
        scaled = block_sum << left_shift
        return scaled, False, False

    right_shift = -exp_diff
    sign = block_sum < 0
    abs_value = -block_sum if sign else block_sum
    # right_shift on an EXT_W = stream_w + 1 = 65-bit unsigned domain.
    width = stream_w + 1
    shifted = rshift_jam_general(abs_value, right_shift, width)
    underflow = False
    if right_shift > 0:
        if right_shift >= width:
            underflow = abs_value != 0
        else:
            mask = (1 << right_shift) - 1
            underflow = (abs_value & mask) != 0
    scaled = -shifted if sign else shifted
    return scaled, False, underflow




def shift_block_to_common_rows(part: BlockPartial,
                               common_exp: int = COMMON_EXP,
                               stream_w: int = STREAM_ACC_W):
    """Return the canonical rows emitted by wallace_variable_shifter.

    A CSA pair defines a value modulo its row width. Scope B first collapses
    the 23-bit row sum to the unique signed block value, then shifts that
    value. This keeps equivalent Wallace encodings mathematically identical.
    The canonical value is emitted in sum with a zero carry row.
    """
    canonical_block_sum = _bits_to_signed(
        (part.sum_row + part.carry_row) & _mask(23), 23)
    canonical_part = BlockPartial(
        block_sum=canonical_block_sum,
        acc_sum_exp=part.acc_sum_exp,
        block_has_nan=part.block_has_nan,
        sum_row=part.sum_row,
        carry_row=part.carry_row,
    )
    scaled, overflow, underflow = scale_block_to_common(
        canonical_part, common_exp=common_exp, stream_w=stream_w)
    return _signed_to_bits(scaled, stream_w), 0, overflow, underflow


def run_block(a_bytes: Iterable[int],
              scale_a: int,
              b_bytes: Iterable[int],
              scale_b: int,
              *,
              common_exp: int = COMMON_EXP,
              stream_w: int = STREAM_ACC_W) -> BlockAccResult:
    """Compute the FP32 pattern for a stream of exactly one block (last_in
    fires after this single block).
    """
    part = _block_sum_and_exp(list(a_bytes), scale_a, list(b_bytes), scale_b)
    scaled, ovf_left, und_right = scale_block_to_common(part, common_exp, stream_w)

    # In the RTL the running stream-acc would saturate carry-save state;
    # for a single block the running accumulator is just ``scaled``.
    acc_value = scaled
    overflow_acc = (acc_value > STREAM_ACC_MAX) or (acc_value < STREAM_ACC_MIN)
    is_overflow = ovf_left or overflow_acc

    fp32_bits = pack_fp32_rne(is_nan=part.block_has_nan,
                              is_overflow=is_overflow,
                              acc_sum=acc_value,
                              int_w=stream_w,
                              common_exp=common_exp)

    return BlockAccResult(
        block_sum=part.block_sum,
        acc_sum_exp=part.acc_sum_exp,
        scaled_value=scaled,
        overflow_left=ovf_left,
        underflow_right=und_right,
        has_nan=part.block_has_nan,
        fp32_bits=fp32_bits,
    )
