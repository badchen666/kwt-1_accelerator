# coding=utf-8
"""Generate signed Q8.8 -> MXFP8 golden vectors for LayerNorm N5."""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
N4 = ROOT / "sim" / "vectors" / "n4"
OUT = ROOT / "sim" / "vectors" / "n5"
sys.path.insert(0, str(ROOT / "model" / "reference"))
from softmax_fx16 import quantize_probability  # noqa: E402

CONTRACT = "LN64-Q88-SIGNED-MXFP8-E4M3-RNE-v1"


def sha256(path):
    # Frozen N4 metadata hashes canonical LF text; the workspace copy may be CRLF.
    return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def signed_scale(maximum):
    """E8M0 scale for a U17.F8 signed-magnitude Block maximum."""
    if not 0 <= maximum <= 32768:
        raise ValueError(f"invalid Q8.8 max-abs code {maximum}")
    if maximum == 0:
        return 127
    for index in range(25):
        if (maximum << 16) <= (448 << index):
            return 103 + index
    raise AssertionError("every Q8.8 maximum must have a legal scale")


def quantize_signed(value, scale):
    """Signed S16.F8 to E4M3, magnitude RNE and project zero 0x80."""
    if not -32768 <= value <= 32767:
        raise ValueError(f"invalid signed Q8.8 code {value}")
    if value == 0 or not 103 <= scale <= 127:
        return 0x80
    sign = 0x80 if value < 0 else 0
    magnitude = abs(value)
    normalized = magnitude << (128 - scale)
    leading = normalized.bit_length() - 1
    if leading < 3:
        return sign | normalized
    shift = leading - 3
    quotient = normalized >> shift
    remainder = normalized & ((1 << shift) - 1) if shift else 0
    half = 1 << (shift - 1) if shift else 0
    rounded = quotient + int(shift > 0 and
                             (remainder > half or (remainder == half and quotient & 1)))
    exponent = leading - 2
    if rounded == 16:
        rounded = 8
        exponent += 1
    # Match the 8-bit RTL port even for deliberately invalid scale/value pairs.
    return sign | ((exponent * 8 + rounded - 8) & 0xFF)


def read_words(path):
    return [int(word, 16) for word in path.read_text(encoding="ascii").split()]


def unpack_groups(words):
    if len(words) % 32:
        raise ValueError("N4 Y vector does not contain complete four-row groups")
    groups = []
    for group in range(len(words) // 32):
        rows = [[0] * 64 for _ in range(4)]
        for pair in range(32):
            packed = words[group * 32 + pair]
            for row in range(4):
                for offset in range(2):
                    raw = (packed >> ((row * 2 + offset) * 16)) & 0xFFFF
                    rows[row][pair * 2 + offset] = raw - 0x10000 if raw & 0x8000 else raw
        groups.append(rows)
    return groups


def make_entries(groups, partial_last=False):
    entries = []
    for group_index, rows in enumerate(groups):
        for block_index in range(2):
            data_bytes = []
            scales = []
            maxima = []
            for row in range(4):
                valid = not (partial_last and group_index == 24 and row == 3)
                values = rows[row][block_index * 32:(block_index + 1) * 32] if valid else [0] * 32
                maximum = max(abs(value) for value in values) if valid else 0
                scale = signed_scale(maximum) if valid else 127
                codes = [quantize_signed(value, scale) if valid else 0x80 for value in values]
                data_bytes.extend(codes)
                scales.append(scale)
                maxima.append(maximum)
            data = sum(value << (8 * index) for index, value in enumerate(data_bytes))
            scale = sum(value << (8 * index) for index, value in enumerate(scales))
            maximum = sum(value << (17 * index) for index, value in enumerate(maxima))
            entries.append({
                "entry": group_index * 2 + block_index,
                "data": data,
                "scale": scale,
                "maximum": maximum,
                "last": block_index == 1,
            })
    return entries


def write_mem(path, values, digits):
    mask = (1 << (digits * 4)) - 1
    with path.open("w", encoding="ascii", newline="\n") as stream:
        for value in values:
            stream.write(f"{value & mask:0{digits}x}\n")
    return sha256(path)


def write_entry_files(prefix, entries):
    return {
        f"{prefix}_data.mem": write_mem(OUT / f"{prefix}_data.mem",
                                        [entry["data"] for entry in entries], 256),
        f"{prefix}_scale.mem": write_mem(OUT / f"{prefix}_scale.mem",
                                         [entry["scale"] for entry in entries], 8),
        f"{prefix}_maxima.mem": write_mem(OUT / f"{prefix}_maxima.mem",
                                          [entry["maximum"] for entry in entries], 17),
    }


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    n4_metadata = json.loads((N4 / "metadata.json").read_text(encoding="utf-8"))
    if sha256(N4 / "n4_y.mem") != n4_metadata["sha256"]["n4_y.mem"]:
        raise ValueError("N4 Y vector hash differs from its frozen metadata")
    groups = unpack_groups(read_words(N4 / "n4_y.mem"))
    entries = make_entries(groups)
    partial_entries = make_entries(groups[:25], partial_last=True)
    hashes = write_entry_files("n5_entry", entries)
    hashes.update(write_entry_files("n5_partial_entry", partial_entries))

    # Exhaust every signed Q8.8 code at every legal scale, plus invalid scales.
    quant_count = 0
    quant_path = OUT / "n5_e4m3_vectors.mem"
    with quant_path.open("w", encoding="ascii", newline="\n") as stream:
        for scale in range(103, 128):
            for value in range(-32768, 32768):
                code = quantize_signed(value, scale)
                stream.write(f"{(value & 0xFFFF):04x}{scale:02x}{code:02x}\n")
                quant_count += 1
        for scale in (0, 102, 128, 255):
            for value in (-32768, -4097, -1, 0, 1, 32767):
                code = quantize_signed(value, scale)
                stream.write(f"{(value & 0xFFFF):04x}{scale:02x}{code:02x}\n")
                quant_count += 1
    hashes[quant_path.name] = sha256(quant_path)

    scale_path = OUT / "n5_scale_vectors.mem"
    with scale_path.open("w", encoding="ascii", newline="\n") as stream:
        for maximum in range(32769):
            stream.write(f"{maximum:05x}{signed_scale(maximum):02x}\n")
    hashes[scale_path.name] = sha256(scale_path)

    # Cross-check the overlapping positive range against the independently
    # validated Softmax integer encoder after aligning Q8.8 to UQ1.15.
    softmax_cross_checks = 0
    for scale in range(103, 120):
        for magnitude in range(257):
            expected = quantize_probability(magnitude << 7, scale) & 0xFF
            actual = quantize_signed(magnitude, scale)
            if actual != expected:
                raise AssertionError((scale, magnitude, actual, expected))
            softmax_cross_checks += 1

    metadata = {
        "status": "PASS",
        "contract": CONTRACT,
        "source_n4_y_sha256": n4_metadata["sha256"]["n4_y.mem"],
        "groups": len(groups),
        "rows": len(groups) * 4,
        "y_entries": len(groups) * 32,
        "mxfp8_entries": len(entries),
        "directed_groups": 25,
        "directed_valid_rows": 99,
        "directed_mxfp8_entries": len(partial_entries),
        "scale_vectors": 32769,
        "e4m3_vectors": quant_count,
        "softmax_cross_checks": softmax_cross_checks,
        "scale_range": [103, 127],
        "zero_code": "0x80",
        "zero_scale": 127,
        "entry_layout": "four 256-bit rows, each 32 signed E4M3 codes; four E8M0 bytes; entry=row_group*2+block_index",
        "sha256": hashes,
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
