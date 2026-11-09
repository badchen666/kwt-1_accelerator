#!/usr/bin/env python3
"""Generate the tiny RV32 firmware executed by the real E203 RTL.

No RISC-V toolchain is required.  The instruction words are kept next to their
assembly meaning so the image can be audited and reproduced byte-for-byte.
"""
from pathlib import Path


def lui(rd: int, imm20: int) -> int:
    return ((imm20 & 0xFFFFF) << 12) | (rd << 7) | 0x37


def addi(rd: int, rs1: int, imm: int) -> int:
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (rd << 7) | 0x13


def andi(rd: int, rs1: int, imm: int) -> int:
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (7 << 12) | (rd << 7) | 0x13


def custom3(rd: int, rs1: int, rs2: int, funct3: int) -> int:
    return (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x7B


def branch(funct3: int, rs1: int, rs2: int, offset: int) -> int:
    imm = offset & 0x1FFF
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) | \
        (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | \
        (((imm >> 1) & 0xF) << 8) | (((imm >> 11) & 1) << 7) | 0x63


def jal(rd: int, offset: int) -> int:
    imm = offset & 0x1FFFFF
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) | \
        (((imm >> 11) & 1) << 20) | (((imm >> 12) & 0xFF) << 12) | \
        (rd << 7) | 0x6F


def sw(rs2: int, rs1: int, offset: int = 0) -> int:
    imm = offset & 0xFFF
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | \
        (2 << 12) | ((imm & 0x1F) << 7) | 0x23


def main() -> None:
    # x1 = 0x0007F800, the shared-SRAM descriptor base.
    # DOORBELL uses custom-3/funct3=7; STATUS uses custom-3/funct3=5.
    # STATUS bit2=error and bit1=done both terminate polling and are reported
    # through the memory-mapped completion store at 0xA007FFF0.
    instructions = [
        (lui(1, 0x00080),                 "lui   x1, 0x00080"),
        (addi(1, 1, -2048),               "addi  x1, x1, -2048"),
        (custom3(0, 1, 0, 7),             "custom3 DOORBELL, rs1=x1"),
        (custom3(2, 0, 0, 5),             "poll: custom3 STATUS, rd=x2"),
        (andi(3, 2, 4),                   "andi  x3, x2, 4"),
        (branch(1, 3, 0, 12),             "bne   x3, x0, complete"),
        (andi(2, 2, 2),                   "andi  x2, x2, 2"),
        (branch(0, 2, 0, -16),            "beq   x2, x0, poll"),
        (lui(3, 0xA0080),                 "complete: lui x3, 0xA0080"),
        (addi(3, 3, -16),                 "addi  x3, x3, -16"),
        (sw(2, 3),                        "sw    x2, 0(x3)"),
        (jal(0, 0),                       "halt: jal x0, halt"),
    ]
    out_dir = Path(__file__).resolve().parents[1] / "sim" / "firmware"
    out_dir.mkdir(parents=True, exist_ok=True)
    with (out_dir / "e203_firmware.hex").open("w", encoding="ascii") as out:
        for word, _ in instructions:
            out.write(f"{word:08x}\n")
    with (out_dir / "e203_firmware.lst").open("w", encoding="ascii") as out:
        for index, (word, text) in enumerate(instructions):
            out.write(f"{0x80000000 + index * 4:08x}: {word:08x}  {text}\n")
    print(f"E203_FIRMWARE_PASS instructions={len(instructions)} output={out_dir}")


if __name__ == "__main__":
    main()
