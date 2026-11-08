"""Streaming accumulator reference.

Mirrors the multi-block USE_ACC path of ``rtl/mxfp8_block_acc.v``:

  for each block:
      compute 23-bit Wallace sum/carry rows and block exponent
      compute shifted 64-bit sum/carry rows via wallace_variable_shifter sem.
      fold rows into finite 66-bit csa5_3_stream_acc state
      track nan, shifter overflow, and stream overflow stickies
  on last_in:
      collapse the final low 64-bit sum/carry rows to the packer input and pop.
"""

from dataclasses import dataclass
from typing import Iterable, List, Optional

from .consts import COMMON_EXP, STREAM_ACC_W
from .block import (
    _bits_to_signed,
    _csa3_2_rows,
    _csa5_3_rows,
    _mask,
    _signed_to_bits,
    block_partial,
    shift_block_to_common_rows,
)
from .pack import pack_fp32_rne


__all__ = ["StreamPop", "StreamAccRef"]


@dataclass(frozen=True)
class StreamPop:
    fp32_bits: int
    block_count: int       # number of blocks accumulated for this pop
    final_acc: int         # raw stream-acc value before pack
    nan_sticky: bool
    shift_overflow_sticky: bool
    acc_overflow: bool


class StreamAccRef:
    """Software model of the per-LLMT stream accumulator.

    Use ``feed`` for each block and inspect ``pending_pops`` (popped via
    ``pop`` in FIFO order). Each ``last`` triggers a pop.
    """

    def __init__(self, common_exp: int = COMMON_EXP, stream_w: int = STREAM_ACC_W):
        self._common_exp = common_exp
        self._stream_w = stream_w
        self._acc_w = stream_w + 2
        self._reset_running_state()
        self._pops: List[StreamPop] = []

    def _reset_running_state(self) -> None:
        self._acc_sum = 0
        self._acc_carry0 = 0
        self._acc_carry1 = 0
        self._nan_sticky = False
        self._shift_overflow_sticky = False
        self._acc_overflow = False
        self._block_count = 0

    @property
    def pending_pops(self) -> int:
        return len(self._pops)

    def _sign_extend_row(self, value: int, from_w: int, to_w: int) -> int:
        return _signed_to_bits(_bits_to_signed(value, from_w), to_w)

    def _sum_overflows_stream_width(self, *rows: int) -> bool:
        total = sum(_bits_to_signed(row, self._acc_w) for row in rows)
        lo = -(1 << (self._stream_w - 1))
        hi = (1 << (self._stream_w - 1)) - 1
        return total < lo or total > hi

    def feed(self,
             a_bytes: Iterable[int],
             scale_a: int,
             b_bytes: Iterable[int],
             scale_b: int,
             *,
             last: bool) -> None:
        part = block_partial(a_bytes, scale_a, b_bytes, scale_b)
        shift_sum, shift_carry, ovf_left, _und_right = shift_block_to_common_rows(
            part, self._common_exp, self._stream_w)

        sum_in_ext = self._sign_extend_row(shift_sum, self._stream_w, self._acc_w)
        carry_in_ext = self._sign_extend_row(shift_carry, self._stream_w, self._acc_w)

        next_overflow = self._sum_overflows_stream_width(
            sum_in_ext, carry_in_ext, self._acc_sum,
            self._acc_carry0, self._acc_carry1)
        next_sum, next_carry0, next_carry1 = _csa5_3_rows(
            sum_in_ext, carry_in_ext, self._acc_sum,
            self._acc_carry0, self._acc_carry1, self._acc_w)
        final_sum, final_carry = _csa3_2_rows(
            next_sum, next_carry0, next_carry1, self._acc_w)
        final_overflow = self._sum_overflows_stream_width(final_sum, final_carry)

        self._nan_sticky |= part.block_has_nan
        self._shift_overflow_sticky |= ovf_left
        self._block_count += 1

        if last:
            final_sum_low = final_sum & _mask(self._stream_w)
            final_carry_low = final_carry & _mask(self._stream_w)
            final_acc = (_bits_to_signed(final_sum_low, self._stream_w)
                         + _bits_to_signed(final_carry_low, self._stream_w))
            acc_overflow = self._acc_overflow or next_overflow or final_overflow
            is_overflow = self._shift_overflow_sticky or acc_overflow
            fp32 = pack_fp32_rne(is_nan=self._nan_sticky,
                                 is_overflow=is_overflow,
                                 acc_sum=final_acc,
                                 int_w=self._stream_w,
                                 common_exp=self._common_exp)
            self._pops.append(StreamPop(
                fp32_bits=fp32,
                block_count=self._block_count,
                final_acc=final_acc,
                nan_sticky=self._nan_sticky,
                shift_overflow_sticky=self._shift_overflow_sticky,
                acc_overflow=acc_overflow,
            ))
            self._reset_running_state()
        else:
            self._acc_sum = next_sum
            self._acc_carry0 = next_carry0
            self._acc_carry1 = next_carry1
            self._acc_overflow |= next_overflow

    def pop(self) -> Optional[StreamPop]:
        if not self._pops:
            return None
        return self._pops.pop(0)
