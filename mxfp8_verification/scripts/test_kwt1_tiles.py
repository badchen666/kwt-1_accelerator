# coding=utf-8
"""KWT-1 real-tile bit-exactness regression for mxfp8_block_acc (phase 3.2).

Reads golden/kwt1_tiles/vectors.json (real weights/activations from KWT-1,
quantized per spec v1.1 §7) via env KWT1_VEC, drives each group through the
DUT and compares acc_fp32_out against StreamAccRef (and against the expected
bits recorded at generation time — guards against golden-version drift).

Run:  make MODULE=test_kwt1_tiles KWT1_VEC=<abs path>/vectors.json
"""
from __future__ import annotations

import json
import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge

from mxfp8 import StreamAccRef

CLK_PERIOD_NS = 10
TIMEOUT_DRAIN = 64


def _pack_block(b: bytes) -> int:
    word = 0
    for i, x in enumerate(b):
        word |= x << (i * 8)
    return word


async def _reset(dut):
    dut.rst_n.value = 0
    dut.valid_in.value = 0
    dut.last_in.value = 0
    dut.data_in_a.value = 0
    dut.data_in_b.value = 0
    dut.shared_scale_a.value = 0
    dut.shared_scale_b.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    for _ in range(2):
        await RisingEdge(dut.clk)


@cocotb.test()
async def kwt1_real_tiles(dut):
    vec_path = os.environ["KWT1_VEC"]
    with open(vec_path, encoding="utf-8") as f:
        groups = json.load(f)["groups"]
    dut._log.info(f"[kwt1] {len(groups)} groups from {vec_path}")

    cocotb.start_soon(Clock(dut.clk, CLK_PERIOD_NS, units="ns").start())
    await _reset(dut)

    failures = []
    for g in groups:
        ref = StreamAccRef()
        blocks = [(bytes.fromhex(ah), sa, bytes.fromhex(bh), sb)
                  for ah, sa, bh, sb in g["blocks"]]
        for (a, sa, b, sb) in blocks[:-1]:
            ref.feed(a, sa, b, sb, last=False)
        a, sa, b, sb = blocks[-1]
        ref.feed(a, sa, b, sb, last=True)
        want = ref.pop()
        assert want is not None
        assert want.fp32_bits == g["fp32_bits"], (
            f"golden drift on {g['name']}: {want.fp32_bits:#010x} != "
            f"{g['fp32_bits']:#010x}")

        for idx, (a, sa, b, sb) in enumerate(blocks):
            dut.valid_in.value = 1
            dut.last_in.value = 1 if idx == len(blocks) - 1 else 0
            dut.data_in_a.value = _pack_block(a)
            dut.data_in_b.value = _pack_block(b)
            dut.shared_scale_a.value = sa
            dut.shared_scale_b.value = sb
            await RisingEdge(dut.clk)
        dut.valid_in.value = 0
        dut.last_in.value = 0

        got = None
        for _ in range(TIMEOUT_DRAIN):
            await RisingEdge(dut.clk)
            if int(dut.valid_out.value) == 1:
                got = int(dut.acc_fp32_out.value) & 0xFFFFFFFF
                break
        if got is None:
            failures.append(f"{g['name']}: valid_out timeout")
        elif got != want.fp32_bits:
            failures.append(f"{g['name']}: got=0x{got:08x} want=0x{want.fp32_bits:08x}")
        for _ in range(4):
            await RisingEdge(dut.clk)

    if failures:
        for line in failures:
            dut._log.error(line)
        raise AssertionError(f"{len(failures)}/{len(groups)} KWT-1 tiles mismatched")
    dut._log.info(f"[kwt1] PASS: {len(groups)}/{len(groups)} groups bit-exact")
