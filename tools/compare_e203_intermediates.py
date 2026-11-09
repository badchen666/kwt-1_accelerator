#!/usr/bin/env python3
"""Compare E203 attention intermediates against the proven host-RTL dumps."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "sim" / "results"
HOST = ROOT / "encoder_full"
E203 = ROOT / "e203_run"


def compare_p_entries() -> None:
    expected = (HOST / "p_entries.bin").read_bytes()
    actual = (E203 / "p_entries.bin").read_bytes()
    assert len(expected) == len(actual) == 200 * 66
    bad = []
    for entry in range(200):
        exp = expected[entry * 66:(entry + 1) * 66]
        act = actual[entry * 66:(entry + 1) * 66]
        if exp != act:
            byte_errors = sum(a != b for a, b in zip(exp, act))
            bad.append((entry, byte_errors, exp.hex(), act.hex()))
    print(f"P_ENTRIES mismatches={len(bad)}/200")
    for entry, count, exp, act in bad[:8]:
        print(f"  entry={entry} byte_errors={count}\n    expected={exp}\n    actual  ={act}")
    assert not bad, "P Entry 有效数据失配"


def expected_packed_entries(name: str, rows: int, kblocks: int):
    codes = (HOST / f"{name}_mxfp8_codes.bin").read_bytes()
    scales = (HOST / f"{name}_mxfp8_scales.bin").read_bytes()
    assert len(codes) == rows * kblocks * 32
    assert len(scales) == rows * kblocks
    data_lines = []
    scale_lines = []
    for rg in range((rows + 1) // 2):
        for kb in range(kblocks):
            payload = bytearray(64)
            scale = 0
            for lane in range(2):
                row = rg * 2 + lane
                if row >= rows:
                    payload[lane * 32:(lane + 1) * 32] = bytes([0x80]) * 32
                    scale |= 127 << (lane * 8)
                    continue
                block = row * kblocks + kb
                payload[lane * 32:(lane + 1) * 32] = codes[block * 32:(block + 1) * 32]
                scale |= scales[block] << (lane * 8)
            words = [int.from_bytes(payload[i:i + 4], "little") for i in range(0, 64, 4)]
            data_lines.append("".join(f"{word:08x}" for word in reversed(words)))
            scale_lines.append(f"{scale:08x}")
    return data_lines, scale_lines


def compare_packed_entries(name: str, rows: int, kblocks: int) -> None:
    """有效行逐位比较；无效 lane 仅接受明确的零或负零编码。"""
    expected_data, expected_scale = expected_packed_entries(name, rows, kblocks)
    actual_data = (E203 / f"{name}_entry_data.hex").read_text().splitlines()
    actual_scale = (E203 / f"{name}_entry_scale.hex").read_text().splitlines()
    count = ((rows + 1) // 2) * kblocks
    assert len(actual_data) == len(actual_scale) == count
    bad_data, bad_scale, bad_padding, alternate_padding = [], [], [], []
    for entry, (exp_line, act_line, exp_scale, act_scale) in enumerate(
            zip(expected_data, actual_data, expected_scale, actual_scale)):
        rg = entry // kblocks
        exp = int(exp_line, 16).to_bytes(64, "little")
        act = int(act_line, 16).to_bytes(64, "little")
        exp_scale, act_scale = int(exp_scale, 16), int(act_scale, 16)
        for lane in range(2):
            row = rg * 2 + lane
            sl = slice(lane * 32, (lane + 1) * 32)
            shift = lane * 8
            if row < rows:
                if act[sl] != exp[sl]:
                    bad_data.append((entry, lane))
                if ((act_scale >> shift) & 0xff) != ((exp_scale >> shift) & 0xff):
                    bad_scale.append((entry, lane))
            else:
                zero = bytes(32)
                negative_zero = bytes([0x80]) * 32
                data_ok = act[sl] in (zero, negative_zero)
                scale_ok = ((act_scale >> shift) & 0xff) in (0, 127)
                if not (data_ok and scale_ok):
                    bad_padding.append((entry, lane))
                elif act[sl] != exp[sl] or act_scale != exp_scale:
                    alternate_padding.append((entry, lane))
    print(f"{name.upper()}_VALID_DATA mismatches={len(bad_data)} locations={bad_data[:20]}")
    print(f"{name.upper()}_VALID_SCALE mismatches={len(bad_scale)} locations={bad_scale[:20]}")
    print(f"{name.upper()}_PADDING alternate_legal={len(alternate_padding)} invalid={len(bad_padding)}")
    for entry, lane in bad_data[:2]:
        print(f"  entry={entry} lane={lane}\n    expected={expected_data[entry]}\n    actual  ={actual_data[entry]}")
    assert not (bad_data or bad_scale or bad_padding), f"{name} Entry 有效数据或填充编码失配"


if __name__ == "__main__":
    compare_packed_entries("q", 99, 2)
    compare_packed_entries("k", 99, 2)
    compare_packed_entries("v", 64, 4)
    compare_p_entries()
    compare_packed_entries("a", 99, 2)
    compare_packed_entries("g", 99, 8)
    print("E203_INTERMEDIATE_COMPARE_PASS")
