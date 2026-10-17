"""Formal-lite property tests (no formal verifier available).

The plan (``docs/plans/2026-06-25_verif_closure_no4096_plan.md`` §5) calls for
local property checks on the leaf arithmetic. No SymbiYosys / JasperGold is
installed in this environment (only VCS + cocotb), so these are expressed as
randomized Python property assertions against the bit-accurate golden model.
The RTL-level counterpart for ``max32_exp`` lives in
``tb/cocotb/max32_exp/test_max32_exp.py`` (output >= all inputs, output in inputs).

Properties checked here:

* ``rshift_jam_16`` / ``rshift_jam_general``: the jam sticky bit equals the OR
  of all bits shifted out (plan §3.4 / §5). Directed shift corners plus a
  randomized sticky-property sweep.
* ``csa3_2``: ``sum + carry == a + b + c`` (mod 2**width) -- the carry-save
  sum-conservation invariant (plan §5).
* ``csa5_3``: ``sum + carry0 + carry1 == a + b + c + d + e`` (mod 2**width).
  The RTL ``csa5_3`` is a threshold counter (carry0 = ">=2 of 5", carry1 =
  ">=4 of 5"); the model encodes both carries at weight 2, which per-bit
  reconstructs the exact popcount and thus conserves the sum mod 2**width.

All randomness is seeded (no host ``PYTHONHASHSEED`` dependence).
"""

from __future__ import annotations

import random

from mxfp8.align import rshift_jam_16, rshift_jam_general
from mxfp8.block import _csa3_2_rows, _csa5_3_rows
from mxfp8.stream import _canonical_signed_sum, _signed_add_overflows


# ---------------- rshift_jam sticky property ----------------


def _dropped_nonzero(value: int, shamt: int, width: int) -> int:
    """1 iff any bit dropped by a right shift of ``shamt`` is nonzero."""
    v = value & ((1 << width) - 1)
    if shamt <= 0:
        return 0
    if shamt >= width:
        return 1 if v else 0
    return 1 if (v & ((1 << shamt) - 1)) else 0


def _jam_expected(value: int, shamt: int, width: int) -> int:
    """Reference jam: (v >> shamt) | sticky(dropped bits), matching the RTL."""
    mask = (1 << width) - 1
    v = value & mask
    if shamt <= 0:
        return v
    if shamt >= width:
        return 1 if v else 0
    sticky = 1 if (v & ((1 << shamt) - 1)) else 0
    return ((v >> shamt) | sticky) & mask


def test_rshift_jam_16_directed():
    # shamt == 0: passthrough.
    assert rshift_jam_16(0xABCD, 0) == 0xABCD
    # shamt == 1: result = (v >> 1) | sticky(dropped bit0).
    assert rshift_jam_16(0x0001, 1) == 1          # 0 | sticky(1) = 1
    assert rshift_jam_16(0x0002, 1) == 1          # 1 | sticky(0) = 1
    assert rshift_jam_16(0x0003, 1) == 1          # 1 | sticky(1) = 1
    assert rshift_jam_16(0x0004, 1) == 2          # 2 | sticky(0) = 2
    # shamt == 15: only bit15 survives into bit0; bits[14:0] are dropped -> sticky.
    assert rshift_jam_16(0x8000, 15) == 1         # bit15 -> 1, sticky(low15=0) -> 1
    assert rshift_jam_16(0x8001, 15) == 1         # 1 | sticky(low15=1) = 1
    assert rshift_jam_16(0x4000, 15) == 1         # bit14 dropped -> sticky(1), bit15=0 -> 1
    assert rshift_jam_16(0x0000, 15) == 0         # nothing set -> 0
    # shamt >= 16: collapses to a single sticky bit.
    assert rshift_jam_16(0x0000, 16) == 0
    assert rshift_jam_16(0x0001, 16) == 1
    assert rshift_jam_16(0xFFFF, 20) == 1
    assert rshift_jam_16(0x0000, 99) == 0


def test_rshift_jam_16_sticky_property():
    rng = random.Random(0x5A16)
    for _ in range(2000):
        value = rng.randrange(0x10000)
        shamt = rng.randrange(0, 18)
        out = rshift_jam_16(value, shamt)
        if shamt >= 16:
            assert out == (1 if value else 0)
            continue
        # Plan §5: sticky == OR of shifted-out bits. The RTL jams that OR into
        # the LSB together with the surviving LSB, so bit0 == surviving_LSB | sticky.
        dropped = _dropped_nonzero(value, shamt, 16)
        surviving_lsb = (value >> shamt) & 1
        assert (out & 1) == (surviving_lsb | dropped), \
            f"sticky/lsb mismatch v=0x{value:04x} sh={shamt}"
        # High bits above the jam LSB are the surviving data minus its LSB.
        assert (out >> 1) == (value >> (shamt + 1)), \
            f"data mismatch v=0x{value:04x} sh={shamt}"
        # Whole-output equivalence to the reference jam.
        assert out == _jam_expected(value, shamt, 16)


def test_rshift_jam_general_sticky_property():
    rng = random.Random(0x6E51)
    for width in (8, 16, 23, 65):
        mask = (1 << width) - 1
        for _ in range(300):
            value = rng.randrange(1 << width)
            shamt = rng.randrange(0, width + 2)
            out = rshift_jam_general(value, shamt, width)
            if shamt >= width:
                assert out == (1 if (value & mask) else 0)
                continue
            dropped = _dropped_nonzero(value, shamt, width)
            surviving_lsb = ((value & mask) >> shamt) & 1
            assert (out & 1) == (surviving_lsb | dropped)
            assert (out >> 1) == ((value & mask) >> (shamt + 1))
            assert out == _jam_expected(value, shamt, width)


# ---------------- csa3_2 / csa5_3 sum conservation ----------------


def test_csa3_2_sum_conservation():
    """sum + carry == a + b + c (mod 2**width)."""
    rng = random.Random(0xC5A3_2)
    for width in (8, 16, 23):
        mask = (1 << width) - 1
        for _ in range(2000):
            a = rng.randrange(1 << width)
            b = rng.randrange(1 << width)
            c = rng.randrange(1 << width)
            sum_row, carry_row = _csa3_2_rows(a, b, c, width)
            assert (sum_row + carry_row) & mask == (a + b + c) & mask, \
                f"csa3_2 w={width} a={a:#x} b={b:#x} c={c:#x}"
            # sum row is the XOR of all three (within mask).
            assert sum_row == ((a ^ b ^ c) & mask)


def test_csa5_3_sum_conservation():
    """sum + carry0 + carry1 == a+b+c+d+e (mod 2**width).

    RTL csa5_3 carry0 = ">=2 of 5", carry1 = ">=4 of 5"; model encodes both at
    weight 2, which reconstructs the per-bit popcount exactly.
    """
    rng = random.Random(0xC5A5_3)
    for width in (8, 16, 23):
        mask = (1 << width) - 1
        for _ in range(2000):
            vals = [rng.randrange(1 << width) for _ in range(5)]
            sum_row, carry0, carry1 = _csa5_3_rows(*vals, width)
            assert (sum_row + carry0 + carry1) & mask == sum(vals) & mask, \
                f"csa5_3 w={width} vals={vals}"
            x = 0
            for v in vals:
                x ^= v
            assert sum_row == (x & mask)


def test_csa5_3_per_bit_popcount():
    """Exhaustive per-bit: sum + 2*carry0 + 2*carry1 == popcount(a..e) for 0..5."""
    for k in range(6):
        bits = [1] * k + [0] * (5 - k)
        a, b, c, d, e = bits
        sum_bit = a ^ b ^ c ^ d ^ e
        carry0 = 1 if k >= 2 else 0
        carry1 = 1 if k >= 4 else 0
        assert sum_bit + 2 * carry0 + 2 * carry1 == k


# ---------------- canonical CSA overflow semantics ----------------


def _equivalent_rows(value: int, width: int, count: int, rng: random.Random):
    mask = (1 << width) - 1
    rows = [rng.randrange(1 << width) for _ in range(count - 1)]
    rows.append((value - sum(rows)) & mask)
    return rows


def test_canonical_overflow_is_independent_of_row_encoding():
    rng = random.Random(0xC5A0_0F10)
    for width in (4, 8, 16, 64):
        lo = -(1 << (width - 1))
        hi = (1 << (width - 1)) - 1
        directed = [lo, lo + 1, -1, 0, 1, hi - 1, hi]
        values = directed + [rng.randint(lo, hi) for _ in range(200)]
        for lhs in values:
            rhs = rng.choice(values)
            want_overflow = not (lo <= lhs + rhs <= hi)
            for _ in range(8):
                acc_rows = _equivalent_rows(lhs, width, 3, rng)
                input_rows = _equivalent_rows(rhs, width, 2, rng)
                canonical_acc = _canonical_signed_sum(acc_rows, width)
                canonical_input = _canonical_signed_sum(input_rows, width)
                assert canonical_acc == lhs
                assert canonical_input == rhs
                assert _signed_add_overflows(
                    canonical_acc, canonical_input, width
                ) == want_overflow
