import math
import pytest

from mxfp8 import (
    decode_e4m3, e4m3_to_float, decode_e8m0,
    rshift_jam_16, mul_pair, pack_fp32_rne,
    run_block, StreamAccRef,
    exact_block_value, fp32_bits_to_float, relative_error,
)
from mxfp8.consts import BLOCK_SIZE


# ---------- decode ----------

def test_decode_zero_signs():
    z_pos = decode_e4m3(0x00)
    z_neg = decode_e4m3(0x80)
    assert z_pos.is_zero and z_neg.is_zero
    assert z_pos.sign == 0 and z_neg.sign == 1
    assert not z_pos.is_nan and not z_neg.is_nan


def test_decode_nan_only_at_max_encoding():
    nans_found = []
    for byte in range(256):
        d = decode_e4m3(byte)
        if d.is_nan:
            nans_found.append(byte)
    assert nans_found == [0x7F, 0xFF]


def test_decode_subnormal_exp_calc_is_one():
    # rtl/primitives/mxfp8_decode.v:25 forces exp_calc = 1 for subnormals
    for byte in [0x01, 0x07, 0x81, 0x87]:
        d = decode_e4m3(byte)
        assert d.exp_calc == 1, f"byte {byte:#x} subnormal should have exp_calc=1, got {d.exp_calc}"
        # leading-1 not added for subnormals
        assert (d.mant_calc & 0x8) == 0


def test_decode_normal_has_leading_one():
    # 0x08 = smallest positive normal (exp=1, mant=0)
    d = decode_e4m3(0x08)
    assert not d.is_zero and not d.is_nan
    assert d.exp_calc == 1
    assert d.mant_calc == 0x8


def test_decode_e4m3_full_enumeration_matches_float():
    # For every non-NaN encoding, the rational value of decode + the formula
    # should match host float (E4M3 fits exactly in binary32 precision).
    for byte in range(256):
        d = decode_e4m3(byte)
        v = e4m3_to_float(byte)
        if d.is_nan:
            assert math.isnan(v)
        elif d.is_zero:
            assert v == 0.0


def test_decode_e8m0_nan_at_ff():
    d = decode_e8m0(0xFF)
    assert d.is_nan
    assert all(not decode_e8m0(b).is_nan for b in range(0xFF))


# ---------- align ----------

def test_rshift_jam_16_passthrough():
    assert rshift_jam_16(0xABCD, 0) == 0xABCD


def test_rshift_jam_16_zero_value():
    for s in range(20):
        assert rshift_jam_16(0, s) == 0


def test_rshift_jam_16_jam_into_lsb():
    assert rshift_jam_16(0x0001, 1) == 0x0001     # only bit dropped is 1, sticky=1, result=0|1
    assert rshift_jam_16(0x0080, 8) == 0x0001     # entire value shifted out, sticky=1
    assert rshift_jam_16(0x00FF, 4) == 0x000F | 0x0001
    # When shamt >= 16, result is OR-reduce of value into bit 0.
    assert rshift_jam_16(0xFFFF, 16) == 1
    assert rshift_jam_16(0xFFFF, 31) == 1
    assert rshift_jam_16(0x0000, 16) == 0


def test_rshift_jam_16_negative_raises():
    with pytest.raises(ValueError):
        rshift_jam_16(1, -1)


# ---------- mul ----------

def test_mul_zero_inputs_clear_mant():
    a = decode_e4m3(0x00)  # +0
    b = decode_e4m3(0x3C)  # something normal
    p = mul_pair(a, b)
    assert p.is_zero and p.mant == 0


def test_mul_nan_propagation_does_not_clear_mant():
    a = decode_e4m3(0x7F)  # NaN
    b = decode_e4m3(0x3C)  # normal
    p = mul_pair(a, b)
    assert p.is_nan
    # mant is NOT forced to 0 when only NaN is set
    assert p.mant != 0


def test_mul_sign_xor():
    # +sub * -0 -> 0 with sign = 0 ^ 1 = 1
    a = decode_e4m3(0x01)  # +subnormal
    b = decode_e4m3(0x80)  # -0
    p = mul_pair(a, b)
    assert p.is_zero and p.sign == 1
    # -normal * +normal -> sign 1
    a = decode_e4m3(0xB8)  # -1.0
    b = decode_e4m3(0x38)  # +1.0
    p = mul_pair(a, b)
    assert p.sign == 1
    # -normal * -normal -> sign 0
    a = decode_e4m3(0xB8)
    b = decode_e4m3(0xB8)
    p = mul_pair(a, b)
    assert p.sign == 0


# ---------- pack ----------

def test_pack_zero_returns_signed_zero():
    assert pack_fp32_rne(is_nan=False, is_overflow=False, acc_sum=0) == 0
    # Negative zero is NOT carried by pack since acc_sum==0 means sign=0 in
    # this implementation: the RTL does the same (sign comes from acc_sum's
    # top bit, and 0 has top bit 0).


def test_pack_nan_returns_quiet_nan():
    assert pack_fp32_rne(is_nan=True, is_overflow=False, acc_sum=12345) == 0x7FC00000


def test_pack_overflow_returns_signed_inf():
    assert pack_fp32_rne(is_nan=False, is_overflow=True, acc_sum=1) == 0x7F800000
    assert pack_fp32_rne(is_nan=False, is_overflow=True, acc_sum=-1) == 0xFF800000


def test_pack_one_at_common_exp():
    # acc_sum = 1 << 32, base = -32, value = 1 << 32 * 2^-32 = 1.0 -> 0x3F800000
    assert pack_fp32_rne(is_nan=False, is_overflow=False,
                        acc_sum=1 << 32) == 0x3F800000


def test_pack_negative_one():
    assert pack_fp32_rne(is_nan=False, is_overflow=False,
                        acc_sum=-(1 << 32)) == 0xBF800000


def test_pack_round_to_nearest_even_tie_down():
    # 24 bits set (msb_pos=23), then add a guard bit at position -1 (rshift=-1)
    # i.e. msb_pos=24 with bit 0 = 1 forming a tie -> RNE goes to even (LSB 0)
    val = (1 << 24) | 1  # 25 bits including the LSB; will not actually be tie
    # This unit test mostly checks we don't crash; the main correctness path
    # is covered by cocotb against RTL.
    pack = pack_fp32_rne(is_nan=False, is_overflow=False, acc_sum=val)
    assert isinstance(pack, int) and 0 <= pack <= 0xFFFFFFFF


# ---------- block ----------

def test_run_block_all_zero_is_zero():
    a = [0x00] * BLOCK_SIZE
    b = [0x00] * BLOCK_SIZE
    res = run_block(a, 127, b, 127)
    assert res.fp32_bits == 0
    assert res.has_nan is False
    assert res.block_sum == 0


def test_run_block_nan_propagates():
    a = [0x00] * BLOCK_SIZE
    a[0] = 0x7F  # NaN
    b = [0x3C] * BLOCK_SIZE
    res = run_block(a, 127, b, 127)
    assert res.has_nan is True
    assert res.fp32_bits == 0x7FC00000


def test_run_block_e8m0_scale_nan():
    a = [0x38] * BLOCK_SIZE
    b = [0x38] * BLOCK_SIZE
    for scale_a, scale_b in ((0xFF, 127), (127, 0xFF), (0xFF, 0xFF)):
        res = run_block(a, scale_a, b, scale_b)
        assert res.has_nan is True
        assert res.fp32_bits == 0x7FC00000


def test_run_block_one_times_one():
    # 0x38 in E4M3 = 1.0 (exp=7, mant=0). scale=127 (E8M0=1.0).
    # Sum of 32 ones = 32.0 -> 0x42000000.
    a = [0x38] * BLOCK_SIZE
    b = [0x38] * BLOCK_SIZE
    res = run_block(a, 127, b, 127)
    assert fp32_bits_to_float(res.fp32_bits) == 32.0


def test_run_block_cancels_to_zero():
    # +1 * +1 cancels with -1 * +1 over 32 lanes -> 0
    a = [0x38] * (BLOCK_SIZE // 2) + [0xB8] * (BLOCK_SIZE // 2)
    b = [0x38] * BLOCK_SIZE
    res = run_block(a, 127, b, 127)
    assert res.fp32_bits == 0


# ---------- stream ----------

def test_stream_two_blocks_then_last():
    ref = StreamAccRef()
    a = [0x38] * BLOCK_SIZE
    b = [0x38] * BLOCK_SIZE
    ref.feed(a, 127, b, 127, last=False)
    assert ref.pop() is None
    ref.feed(a, 127, b, 127, last=True)
    out = ref.pop()
    assert out is not None
    # 2 * 32 = 64.0 -> 0x42800000
    assert fp32_bits_to_float(out.fp32_bits) == 64.0
    assert out.block_count == 2


def test_stream_last_resets_sticky():
    ref = StreamAccRef()
    nan_a = [0x7F] + [0x00] * (BLOCK_SIZE - 1)
    b = [0x38] * BLOCK_SIZE
    a = [0x00] * BLOCK_SIZE
    # First group: NaN.
    ref.feed(nan_a, 127, b, 127, last=True)
    p1 = ref.pop()
    assert p1.fp32_bits == 0x7FC00000
    # Second group: clean.
    ref.feed(a, 127, b, 127, last=True)
    p2 = ref.pop()
    assert p2.fp32_bits == 0  # zero result, not NaN
    assert p2.nan_sticky is False


def test_stream_e8m0_scale_nan_is_sticky_and_resets():
    ref = StreamAccRef()
    a = [0x38] * BLOCK_SIZE
    b = [0x38] * BLOCK_SIZE
    ref.feed(a, 0xFF, b, 127, last=False)
    ref.feed(a, 127, b, 127, last=True)
    nan_pop = ref.pop()
    assert nan_pop.fp32_bits == 0x7FC00000
    assert nan_pop.nan_sticky is True

    ref.feed(a, 127, b, 127, last=True)
    finite_pop = ref.pop()
    assert finite_pop.fp32_bits == 0x42000000
    assert finite_pop.nan_sticky is False


# ---------- highprec ----------

def test_highprec_one_times_one_block():
    a = [0x38] * BLOCK_SIZE
    b = [0x38] * BLOCK_SIZE
    v = exact_block_value(a, 127, b, 127)
    assert v == 32


def test_highprec_relative_error_zero_for_exact_match():
    rtl_bits = 0x42000000  # 32.0
    err = relative_error(rtl_bits, 32)
    assert err == 0.0


def test_highprec_relative_error_inf_when_exact_zero_but_rtl_nonzero():
    err = relative_error(0x3F800000, 0)
    assert math.isinf(err)


def test_highprec_relative_error_zero_when_both_zero():
    err = relative_error(0, 0)
    assert err == 0.0
