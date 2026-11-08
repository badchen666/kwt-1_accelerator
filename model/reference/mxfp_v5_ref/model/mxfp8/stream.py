"""Streaming accumulator reference.

Mirrors the multi-block USE_ACC path of ``rtl/compat/mxfp8_block_acc.v``:

  for each block:
      compute 23-bit Wallace sum/carry rows and block exponent
      canonicalize and shift the block CPA value via wallace_variable_shifter
      fold it into the finite 66-bit csa5_3_stream_acc state
      detect stream overflow from canonical 64-bit values plus one guard bit
  on last_in:
      emit a canonical low 64-bit sum row with zero carry and pop.
"""

from dataclasses import dataclass
from typing import Iterable, List, Optional

from .consts import COMMON_EXP, STREAM_ACC_W
from .block import (
    _bits_to_signed,
    _csa5_3_rows,
    _mask,
    _signed_to_bits,
    block_partial,
    shift_block_to_common_rows,
)
from .pack import pack_fp32_rne


__all__ = ["StreamPop", "StreamAccRef"]


def _canonical_signed_sum(rows: Iterable[int], width: int) -> int:
    """Interpret redundant rows through their unique modulo-2**width sum."""
    return _bits_to_signed(sum(rows) & _mask(width), width)


def _signed_add_overflows(lhs: int, rhs: int, width: int) -> bool:
    """Return whether the exact one-guard-bit sum is outside signed width."""
    total = lhs + rhs
    return total < -(1 << (width - 1)) or total > (1 << (width - 1)) - 1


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

    def _canonical_acc_value(self) -> int:
        return _canonical_signed_sum(
            (self._acc_sum, self._acc_carry0, self._acc_carry1),
            self._stream_w,
        )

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

        input_value = _canonical_signed_sum(
            (shift_sum, shift_carry), self._stream_w)
        current_value = self._canonical_acc_value()
        next_value = current_value + input_value
        next_overflow = _signed_add_overflows(
            current_value, input_value, self._stream_w)
        next_sum, next_carry0, next_carry1 = _csa5_3_rows(
            sum_in_ext, carry_in_ext, self._acc_sum,
            self._acc_carry0, self._acc_carry1, self._acc_w)
        self._nan_sticky |= part.block_has_nan
        self._shift_overflow_sticky |= ovf_left
        self._block_count += 1

        if last:
            final_acc = _bits_to_signed(next_value, self._stream_w)
            acc_overflow = self._acc_overflow or next_overflow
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
