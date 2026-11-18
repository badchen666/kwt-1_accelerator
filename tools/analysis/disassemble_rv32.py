#!/usr/bin/env python3
"""Small RV32I disassembler for auditing the checked-in E203 copy firmware."""
from pathlib import Path
import argparse

REG = [f"x{i}" for i in range(32)]


def sign(value, bits):
    return value - (1 << bits) if value & (1 << (bits - 1)) else value


def disasm(word, pc):
    op = word & 0x7f
    rd = (word >> 7) & 31
    f3 = (word >> 12) & 7
    rs1 = (word >> 15) & 31
    rs2 = (word >> 20) & 31
    f7 = word >> 25
    if op == 0x37:
        return f"lui {REG[rd]},0x{word >> 12:x}"
    if op == 0x17:
        return f"auipc {REG[rd]},0x{word >> 12:x}"
    if op == 0x6f:
        imm = ((word >> 31) << 20) | (((word >> 21) & 0x3ff) << 1) | (((word >> 20) & 1) << 11) | (((word >> 12) & 0xff) << 12)
        imm = sign(imm, 21)
        return f"jal {REG[rd]},0x{pc + imm:08x}  # {imm:+d}"
    if op == 0x67:
        return f"jalr {REG[rd]},{sign(word >> 20, 12)}({REG[rs1]})"
    if op == 0x63:
        imm = ((word >> 31) << 12) | (((word >> 7) & 1) << 11) | (((word >> 25) & 0x3f) << 5) | (((word >> 8) & 0xf) << 1)
        imm = sign(imm, 13)
        name = ["beq", "bne", "?", "?", "blt", "bge", "bltu", "bgeu"][f3]
        return f"{name} {REG[rs1]},{REG[rs2]},0x{pc + imm:08x}  # {imm:+d}"
    if op == 0x03:
        name = ["lb", "lh", "lw", "?", "lbu", "lhu", "?", "?"][f3]
        return f"{name} {REG[rd]},{sign(word >> 20, 12)}({REG[rs1]})"
    if op == 0x23:
        imm = sign(((word >> 25) << 5) | ((word >> 7) & 31), 12)
        name = ["sb", "sh", "sw", "?", "?", "?", "?", "?"][f3]
        return f"{name} {REG[rs2]},{imm}({REG[rs1]})"
    if op == 0x13:
        imm = sign(word >> 20, 12)
        if f3 == 1:
            return f"slli {REG[rd]},{REG[rs1]},{(word >> 20) & 31}"
        if f3 == 5:
            return f"{'srai' if f7 == 0x20 else 'srli'} {REG[rd]},{REG[rs1]},{(word >> 20) & 31}"
        name = ["addi", "?", "slti", "sltiu", "xori", "?", "ori", "andi"][f3]
        return f"{name} {REG[rd]},{REG[rs1]},{imm}"
    if op == 0x33:
        names = {(0, 0): "add", (0, 0x20): "sub", (1, 0): "sll", (2, 0): "slt", (3, 0): "sltu", (4, 0): "xor", (5, 0): "srl", (5, 0x20): "sra", (6, 0): "or", (7, 0): "and"}
        return f"{names.get((f3, f7), '?')} {REG[rd]},{REG[rs1]},{REG[rs2]}"
    if op == 0x0f:
        return "fence"
    if op == 0x73:
        if f3 == 0:
            return {0x10500073: "wfi", 0x00000073: "ecall"}.get(word, "system")
        csr = word >> 20
        name = {1: "csrrw", 2: "csrrs", 3: "csrrc", 5: "csrrwi", 6: "csrrsi", 7: "csrrci"}.get(f3, "?")
        return f"{name} {REG[rd]},0x{csr:x},{REG[rs1]}"
    if op == 0x7b:
        return f"custom3 rd={REG[rd]},rs1={REG[rs1]},rs2={REG[rs2]},funct3={f3}"
    return f".word 0x{word:08x}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("firmware", type=Path)
    parser.add_argument("--base", type=lambda x: int(x, 0), default=0x80000000)
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--stop", type=int)
    args = parser.parse_args()
    words = [int(x, 16) for x in args.firmware.read_text().split()]
    stop = len(words) if args.stop is None else min(args.stop, len(words))
    for index in range(args.start, stop):
        pc = args.base + index * 4
        print(f"{pc:08x} [{index:03d}]: {words[index]:08x}  {disasm(words[index], pc)}")


if __name__ == "__main__":
    main()
