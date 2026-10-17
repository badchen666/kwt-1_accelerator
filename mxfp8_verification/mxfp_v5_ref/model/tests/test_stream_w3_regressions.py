from __future__ import annotations

import hashlib
import json
from pathlib import Path

import pytest

import mxfp8.block as block_model
from mxfp8 import StreamAccRef
from mxfp8.consts import STREAM_ACC_MAX, STREAM_ACC_MIN
from mxfp8.pack import pack_fp32_rne


DATA_DIR = Path(__file__).parent / "data" / "final_100k_w3_mismatches"
CASES = json.loads((DATA_DIR / "cases.json").read_text())["cases"]
BLOCKS_PER_SAMPLE = 128
BYTES_PER_BLOCK = 66


def _stimulus(case: dict) -> bytes:
    raw = (DATA_DIR / case["stimulus"]).read_bytes()
    assert len(raw) == BLOCKS_PER_SAMPLE * BYTES_PER_BLOCK
    assert hashlib.sha256(raw).hexdigest() == case["stimulus_sha256"]
    return raw


def _feed_reference(raw: bytes):
    reference = StreamAccRef()
    for block_index in range(BLOCKS_PER_SAMPLE):
        record = raw[
            block_index * BYTES_PER_BLOCK:
            (block_index + 1) * BYTES_PER_BLOCK
        ]
        reference.feed(
            record[:32], record[64], record[32:64], record[65],
            last=block_index == BLOCKS_PER_SAMPLE - 1,
        )
    result = reference.pop()
    assert result is not None
    return result


def _exact_integer_reference(raw: bytes):
    running_sum = 0
    prefix_overflow = False
    shift_overflow = False
    has_nan = False
    for block_index in range(BLOCKS_PER_SAMPLE):
        record = raw[
            block_index * BYTES_PER_BLOCK:
            (block_index + 1) * BYTES_PER_BLOCK
        ]
        partial = block_model.block_partial(
            record[:32], record[64], record[32:64], record[65]
        )
        scaled, block_shift_overflow, _ = block_model.scale_block_to_common(partial)
        running_sum += scaled
        prefix_overflow |= not (
            STREAM_ACC_MIN <= running_sum <= STREAM_ACC_MAX
        )
        shift_overflow |= block_shift_overflow
        has_nan |= partial.block_has_nan

    bits = pack_fp32_rne(
        is_nan=has_nan,
        is_overflow=shift_overflow or prefix_overflow,
        acc_sum=running_sum,
    )
    return bits, running_sum, prefix_overflow, shift_overflow


@pytest.mark.parametrize("case", CASES, ids=lambda case: case["id"])
def test_fixed_repro_matches_topology_independent_integer_reference(case):
    raw = _stimulus(case)
    model = _feed_reference(raw)
    exact_bits, exact_acc, prefix_overflow, shift_overflow = (
        _exact_integer_reference(raw)
    )

    assert not prefix_overflow
    assert not shift_overflow
    assert not model.acc_overflow
    assert not model.shift_overflow_sticky
    assert model.final_acc == exact_acc
    assert model.fp32_bits == exact_bits
    assert (model.fp32_bits & 0x7FFFFFFF) != 0x7F800000


def test_all_ten_captured_pseudo_infinities_become_correct_finite():
    captured_inf = 0
    repaired_inf = 0
    for case in CASES:
        captured_inf += (
            int(case["dut_bits"], 0) & 0x7FFFFFFF
        ) == 0x7F800000
        repaired_inf += (
            _feed_reference(_stimulus(case)).fp32_bits & 0x7FFFFFFF
        ) == 0x7F800000

    assert captured_inf == 10
    assert repaired_inf == 0


def test_scope_b_result_is_independent_of_equivalent_wallace_topology(monkeypatch):
    w3_bits = [_feed_reference(_stimulus(case)).fp32_bits for case in CASES]
    monkeypatch.setattr(
        block_model,
        "_wallace_tree_rows",
        block_model._wallace_tree_rows_legacy_5_3,
    )
    legacy_bits = [_feed_reference(_stimulus(case)).fp32_bits for case in CASES]

    exact_bits = [_exact_integer_reference(_stimulus(case))[0] for case in CASES]
    assert w3_bits == legacy_bits == exact_bits
