#!/usr/bin/env python3
"""Patch the validated range-copy firmware with a counted early doorbell hook.

The original copy loop and WFI completion path remain unchanged.  At each
chunk boundary the hook compares the completed chunk count with the target
written by the harness at 0x9000fff8.  A zero target preserves late doorbell.
"""
from pathlib import Path
import argparse
import hashlib
import json
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools" / "analysis"))
from disassemble_rv32 import disasm


def lui(rd, imm20):
    return ((imm20 & 0xfffff) << 12) | (rd << 7) | 0x37


def addi(rd, rs1, imm):
    return ((imm & 0xfff) << 20) | (rs1 << 15) | (rd << 7) | 0x13


def lw(rd, rs1, offset=0):
    return ((offset & 0xfff) << 20) | (rs1 << 15) | (2 << 12) | (rd << 7) | 0x03


def custom3(rd, rs1, rs2, funct3):
    return (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x7b


def branch(funct3, rs1, rs2, offset):
    imm = offset & 0x1fff
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3f) << 25) | \
        (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | \
        (((imm >> 1) & 0xf) << 8) | (((imm >> 11) & 1) << 7) | 0x63


def jal(rd, offset):
    imm = offset & 0x1fffff
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3ff) << 21) | \
        (((imm >> 11) & 1) << 20) | (((imm >> 12) & 0xff) << 12) | \
        (rd << 7) | 0x6f


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=Path,
                        default=ROOT / "sim/firmware/e203_cpu_copy_wfi.hex")
    parser.add_argument("--output", type=Path,
                        default=ROOT / "sim/firmware/e203_cpu_copy_pipeline.hex")
    args = parser.parse_args()
    base = 0x80000000
    words = [int(text, 16) for text in args.input.read_text().split()]
    source_sha = hashlib.sha256(args.input.read_bytes()).hexdigest()
    if len(words) != 379 or words[:2] != [0x00000013, 0x00000013] or \
            words[360] != 0xa85ff06f or words[366] != 0x000010b7 or \
            words[367] != 0x00008093:
        raise RuntimeError("unexpected range-copy firmware; refusing to patch")

    wait_pc = base + 9 * 4
    hook_pc = base + len(words) * 4
    words[0] = addi(30, 0, 0)  # completed chunks
    words[1] = addi(31, 0, 0)  # early doorbell issued
    words[360] = jal(0, hook_pc - (base + 360 * 4))
    words[367] = branch(1, 31, 0, 8)  # skip duplicate tail doorbell
    hook = [
        branch(1, 31, 0, wait_pc - hook_pc),
        addi(30, 30, 1),
        lui(8, 0x90010),
        lw(8, 8, -8),  # 0x9000fff8: doorbell after this many chunks
        branch(1, 30, 8, wait_pc - (hook_pc + 16)),
        addi(31, 0, 1),
        lui(1, 0x00001),
        custom3(0, 1, 0, 7),
        jal(0, wait_pc - (hook_pc + 32)),
    ]
    words += hook
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("".join(f"{word:08x}\n" for word in words), encoding="ascii")
    listing = args.output.with_suffix(".lst")
    listing.write_text("".join(
        f"{base + index * 4:08x}: {word:08x}  {disasm(word, base + index * 4)}\n"
        for index, word in enumerate(words)), encoding="ascii")
    metadata = args.output.with_suffix(".json")
    metadata.write_text(json.dumps(dict(
        source=str(args.input), source_sha256=source_sha,
        firmware_words=len(words), doorbell_target_mailbox="0x9000fff8",
        completed_chunk_register="x30", doorbell_issued_register="x31",
        hook_pc=hex(hook_pc), zero_target_means_late_doorbell=True), indent=2) + "\n")
    print(f"E203_PIPELINE_FIRMWARE_PASS words={len(words)} hook={hook_pc:#x} output={args.output}")


if __name__ == "__main__":
    main()
