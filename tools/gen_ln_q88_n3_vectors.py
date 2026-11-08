# coding=utf-8
"""Generate N3 RTL vectors from the complete N0 directed/random row suite."""
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vxe_design" / "model"))
from ln_q88_online import CONTRACT, EPSILON_CODE, WIDTH  # noqa: E402

OUT = ROOT / "vxe_design" / "sim" / "vectors" / "n3"


def n0_rows(random_rows=4096):
    """Reproduce the X portion of ln_q88_online.self_test exactly."""
    rng = np.random.default_rng(20261107)
    xs = []
    for _ in range(random_rows):
        xs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
        # Consume the gamma and beta draws so subsequent directed construction
        # has exactly the same random stream as the N0 self-test.
        rng.integers(128, 513, WIDTH, dtype=np.int32)
        rng.integers(-2048, 2049, WIDTH, dtype=np.int32)
    for _ in range(256):
        xs.append(rng.integers(-32768, 32768, WIDTH, dtype=np.int32))
        rng.integers(-32768, 32768, WIDTH, dtype=np.int32)
        rng.integers(-32768, 32768, WIDTH, dtype=np.int32)
    for value in (-32768, -2048, 0, 2048, 32767):
        xs.append(np.full(WIDTH, value, dtype=np.int32))
    for value in (-32768, -1024, 0, 1024, 32767):
        for delta in (-32, -1, 1, 31, 32, 96):
            row = np.full(WIDTH, value, dtype=np.int32)
            row[0] = np.clip(value + delta, -32768, 32767)
            xs.append(row)
    alternating = np.full(WIDTH, -32768, dtype=np.int32)
    alternating[1::2] = 32767
    xs.append(alternating)
    return np.stack(xs).astype(np.int16)


def packed(values, width):
    mask = (1 << width) - 1
    result = 0
    for index, value in enumerate(values):
        result |= (int(value) & mask) << (index * width)
    return result


def write_mem(path, lines, digits):
    text = "".join(f"{value:0{digits}x}\n" for value in lines)
    path.write_text(text, encoding="ascii")
    return hashlib.sha256(text.encode("ascii")).hexdigest()


def main():
    x = n0_rows()
    assert x.shape == (4388, 64)
    assert x.shape[0] % 4 == 0
    groups = x.shape[0] // 4
    sums, squares, ds, vs, flags = [], [], [], [], []
    for group in range(groups):
        group_s, group_q, group_d, group_v, group_flags = [], [], [], [], []
        for row in range(4):
            values = [int(value) for value in x[group * 4 + row]]
            total = sum(values)
            square_total = sum(value * value for value in values)
            middle = (square_total << 6) - total * total
            assert -(1 << 21) <= total < (1 << 21)
            assert 0 <= square_total < (1 << 37)
            assert 0 <= middle < (1 << 43)
            variance = middle + EPSILON_CODE
            assert 0 < variance < (1 << 44)
            # Independent variance identity, including every N0 row.
            direct = sum((64 * value - total) ** 2 for value in values)
            assert direct == 64 * middle
            group_s.append(total)
            group_q.append(square_total)
            group_d.append(middle)
            group_v.append(variance)
            group_flags.append(int(middle == 0))
        sums.append(packed(group_s, 22))
        squares.append(packed(group_q, 37))
        ds.append(packed(group_d, 43))
        vs.append(packed(group_v, 44))
        # Four constant bits plus four three-bit error fields; all errors are OK.
        flags.append(packed(group_flags, 1))

    entries = []
    for group in range(groups):
        for pair in range(32):
            lanes = []
            for row in range(4):
                lanes.extend((int(x[group * 4 + row, pair * 2]),
                              int(x[group * 4 + row, pair * 2 + 1])))
            entries.append(packed(lanes, 16))

    OUT.mkdir(parents=True, exist_ok=True)
    hashes = {
        "n3_x.mem": write_mem(OUT / "n3_x.mem", entries, 32),
        "n3_s.mem": write_mem(OUT / "n3_s.mem", sums, 22),
        "n3_q.mem": write_mem(OUT / "n3_q.mem", squares, 37),
        "n3_d.mem": write_mem(OUT / "n3_d.mem", ds, 43),
        "n3_v.mem": write_mem(OUT / "n3_v.mem", vs, 44),
        "n3_flags.mem": write_mem(OUT / "n3_flags.mem", flags, 1),
    }
    metadata = {
        "status": "PASS",
        "contract": CONTRACT,
        "rows": int(x.shape[0]),
        "groups": groups,
        "entries": len(entries),
        "constant_rows": sum(
            int(int((ds[g] >> (row * 43)) & ((1 << 43) - 1)) == 0)
            for g in range(groups) for row in range(4)
        ),
        "sha256": hashes,
        "note": "S/Q/D/V are independent whole-row integer references; downstream rsqrt/affine errors do not suppress N3 statistics.",
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
