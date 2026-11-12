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


def store(funct3: int, rs2: int, rs1: int, offset: int = 0) -> int:
    imm = offset & 0xFFF
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | \
        (funct3 << 12) | ((imm & 0x1F) << 7) | 0x23


def sw(rs2: int, rs1: int, offset: int = 0) -> int:
    return store(2, rs2, rs1, offset)


def sb(rs2: int, rs1: int, offset: int = 0) -> int:
    return store(0, rs2, rs1, offset)


def load(funct3: int, rd: int, rs1: int, offset: int = 0) -> int:
    return ((offset & 0xFFF) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x03


def lw(rd: int, rs1: int, offset: int = 0) -> int:
    return load(2, rd, rs1, offset)


def lbu(rd: int, rs1: int, offset: int = 0) -> int:
    return load(4, rd, rs1, offset)


def srli(rd: int, rs1: int, shamt: int) -> int:
    return ((shamt & 0x1F) << 20) | (rs1 << 15) | (5 << 12) | (rd << 7) | 0x13


def add(rd: int, rs1: int, rs2: int) -> int:
    return (rs2 << 20) | (rs1 << 15) | (rd << 7) | 0x33


def main() -> None:
    # Header bits[31:5] hold the absolute destination and bits[2:0] the type:
    # 0=one 32-byte record, 1=one scale, 2=contiguous data16, 3=packed scale16,
    # 4=strided data16. All multi-record paths use fixed-offset instructions.
    instructions = [
        (lui(1, 0x90000),                 "lui   x1, 0x90000       # DTCM read pointer"),
        (addi(2, 0, 321),                 "addi  x2, x0, 321       # stream records"),
        (addi(8, 0, 2),                   "addi  x8, x0, 2          # contiguous data16"),
        (addi(9, 0, 3),                   "addi  x9, x0, 3          # packed scale16"),
        (addi(10, 0, 4),                  "addi  x10, x0, 4         # strided data16"),
        (lw(3, 1),                        "record: lw x3, 0(x1)     # header"),
        (andi(5, 3, -32),                 "andi  x5, x3, -32        # absolute destination"),
        (andi(4, 3, 7),                   "andi  x4, x3, 7          # record type"),
        (branch(0, 4, 8, 32),             "beq   x4, x8, burst16"),
        (branch(0, 4, 0, 2228),           "beq   x4, x0, full_record"),
        (branch(0, 4, 9, 1056),           "beq   x4, x9, scale16"),
        (branch(0, 4, 10, 1188),          "beq   x4, x10, strided16"),
        (lbu(6, 1, 4),                    "tail: lbu x6, 4(x1)"),
        (sb(6, 5),                        "sb    x6, 0(x5)"),
        (addi(1, 1, 8),                   "addi  x1, x1, 8"),
        (jal(0, 2272),                    "jal   x0, record_done"),
    ]
    for block in range(16):
        for word in range(8):
            flat = block * 8 + word
            instructions.append((lw(6, 1, 4 + flat * 4),
                                 f"burst16: lw x6, {4 + flat * 4}(x1)" if flat == 0 else
                                 f"lw    x6, {4 + flat * 4}(x1)"))
            instructions.append((sw(6, 5, flat * 4), f"sw    x6, {flat * 4}(x5)"))
    instructions += [
        (addi(1, 1, 516),                 "addi  x1, x1, 516        # header + 512 B"),
        (jal(0, 1240),                    "jal   x0, record_done"),
    ]
    for scale in range(16):
        instructions.append((lbu(6, 1, 4 + scale),
                             f"scale16: lbu x6, {4 + scale}(x1)" if scale == 0 else
                             f"lbu     x6, {4 + scale}(x1)"))
        instructions.append((sb(6, 5, scale * 128),
                             f"sb      x6, {scale * 128}(x5)"))
    instructions += [
        (addi(1, 1, 20),                  "addi  x1, x1, 20         # header + 16 B"),
        (jal(0, 1104),                    "jal   x0, record_done"),
    ]
    for block in range(16):
        for word in range(8):
            flat = block * 8 + word
            destination = block * 128 + word * 4
            instructions.append((lw(6, 1, 4 + flat * 4),
                                 f"strided16: lw x6, {4 + flat * 4}(x1)" if flat == 0 else
                                 f"lw       x6, {4 + flat * 4}(x1)"))
            instructions.append((sw(6, 5, destination), f"sw       x6, {destination}(x5)"))
    instructions += [
        (addi(1, 1, 516),                 "addi  x1, x1, 516        # header + 512 B"),
        (jal(0, 72),                      "jal   x0, record_done"),
    ]
    for word in range(8):
        instructions.append((lw(6, 1, 4 + word * 4),
                             f"full_record: lw x6, {4 + word * 4}(x1)" if word == 0 else
                             f"lw    x6, {4 + word * 4}(x1)"))
        instructions.append((sw(6, 5, word * 4), f"sw    x6, {word * 4}(x5)"))
    instructions += [
        (addi(1, 1, 36),                  "addi  x1, x1, 36"),
        (addi(2, 2, -1),                  "record_done: addi x2, x2, -1"),
        (branch(1, 2, 0, -2316),          "bne   x2, x0, record"),
        (lui(1, 0x00001),                 "lui   x1, 0x00001       # descriptor base"),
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
