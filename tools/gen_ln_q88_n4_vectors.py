# coding=utf-8
"""Generate N4 R/N/Y vectors using the frozen A6/F12 LUT golden model."""
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vxe_design" / "model"))
sys.path.insert(0, str(ROOT / "vxe_design" / "tools"))
from gen_ln_q88_n3_vectors import n0_rows  # noqa: E402
from ln_q88_online import CONTRACT as STATS_CONTRACT, OK, rne_ref  # noqa: E402
from ln_q88_rsqrt_lut import CONTRACT, make_lut, ln_rows_lut_numba  # noqa: E402

OUT = ROOT / "vxe_design" / "sim" / "vectors" / "n4"


def packed(values, width):
    mask = (1 << width) - 1
    result = 0
    for index, value in enumerate(values):
        result |= (int(value) & mask) << (index * width)
    return result


def write_mem(path, values, digits):
    mask = (1 << (digits * 4)) - 1
    text = "".join(f"{int(value) & mask:0{digits}x}\n" for value in values)
    path.write_text(text, encoding="ascii")
    return hashlib.sha256(text.encode("ascii")).hexdigest()


def main():
    x_all = n0_rows()
    rng = np.random.default_rng(640088)
    gamma = rng.integers(128, 513, 64, dtype=np.int32).astype(np.int16)
    beta = rng.integers(-2048, 2049, 64, dtype=np.int32).astype(np.int16)
    tables = make_lut(6)
    reference = ln_rows_lut_numba(x_all, gamma, beta, tables, 6, 12)
    y_all, errors, _, _, _, _, reciprocals, constants = reference[:8]

    source_groups = []
    for group in range(x_all.shape[0] // 4):
        if np.all(errors[group * 4:group * 4 + 4] == OK):
            source_groups.append(group)
    x = np.stack([x_all[group * 4:group * 4 + 4] for group in source_groups])
    y = np.stack([y_all[group * 4:group * 4 + 4] for group in source_groups])
    r = np.stack([reciprocals[group * 4:group * 4 + 4] for group in source_groups])
    c = np.stack([constants[group * 4:group * 4 + 4] for group in source_groups])
    groups = len(source_groups)

    x_entries, n_entries, y_entries = [], [], []
    y_mismatches = 0
    for group in range(groups):
        for pair in range(32):
            x_lanes, n_lanes, y_lanes = [], [], []
            for row in range(4):
                total = sum(int(value) for value in x[group, row])
                for offset in range(2):
                    col = pair * 2 + offset
                    value = int(x[group, row, col])
                    centered = (value << 6) - total
                    normalized = 0 if c[group, row] else rne_ref(
                        centered * int(r[group, row]), 13)
                    affine = normalized * int(gamma[col]) + (int(beta[col]) << 12)
                    output = rne_ref(affine, 12)
                    y_mismatches += int(output != int(y[group, row, col]))
                    x_lanes.append(value)
                    n_lanes.append(normalized)
                    y_lanes.append(output)
            x_entries.append(packed(x_lanes, 16))
            n_entries.append(packed(n_lanes, 18))
            y_entries.append(packed(y_lanes, 16))
    assert y_mismatches == 0

    OUT.mkdir(parents=True, exist_ok=True)
    hashes = {
        "n4_x.mem": write_mem(OUT / "n4_x.mem", x_entries, 32),
        "n4_r.mem": write_mem(OUT / "n4_r.mem", [packed(row, 18) for row in r], 18),
        "n4_n.mem": write_mem(OUT / "n4_n.mem", n_entries, 36),
        "n4_y.mem": write_mem(OUT / "n4_y.mem", y_entries, 32),
        "n4_gamma.mem": write_mem(OUT / "n4_gamma.mem", gamma, 4),
        "n4_beta.mem": write_mem(OUT / "n4_beta.mem", beta, 4),
    }
    metadata = {
        "status": "PASS",
        "contract": CONTRACT,
        "statistics_contract": STATS_CONTRACT,
        "source_rows": int(x_all.shape[0]),
        "source_groups": int(x_all.shape[0] // 4),
        "valid_groups": groups,
        "valid_rows": groups * 4,
        "entries": groups * 32,
        "excluded_groups_with_any_error": int(x_all.shape[0] // 4 - groups),
        "constant_rows": int(np.count_nonzero(c)),
        "golden_y_cross_check_mismatches": y_mismatches,
        "source_group_indices": source_groups,
        "gamma_sha256": hashes["n4_gamma.mem"],
        "beta_sha256": hashes["n4_beta.mem"],
        "sha256": hashes,
        "note": "Only all-OK groups enter the normal full-chain suite. Invalid statistics and LUT range errors are covered by N3 and the standalone LUT suite.",
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in metadata.items()
                      if key != "source_group_indices"}, indent=2))


if __name__ == "__main__":
    main()
