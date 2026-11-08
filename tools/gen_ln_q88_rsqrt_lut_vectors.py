# coding=utf-8
"""Generate ROM images and full-rate RTL vectors for the selected A6 rsqrt LUT."""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vxe_design" / "model"))
sys.path.insert(0, str(ROOT / "vxe_design" / "tools"))
from gen_ln_q88_n3_vectors import n0_rows  # noqa: E402
from ln_q88_online import MAX_RSQRT_CODE, WIDTH, ln_rows_serial  # noqa: E402
from ln_q88_rsqrt_lut import (  # noqa: E402
    CONTRACT, make_lut, rsqrt_lut_ref, save_tables,
)

OUT = ROOT / "vxe_design" / "sim" / "vectors" / "rsqrt_lut_a6"
ADDRESS_BITS = 6
FRACTION_BITS = 12


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    tables = make_lut(ADDRESS_BITS)
    save_tables(OUT, tables)
    x = n0_rows()
    exact = ln_rows_serial(x, np.full(WIDTH, 256, dtype=np.int16),
                           np.zeros(WIDTH, dtype=np.int16))
    rng = np.random.default_rng(20261107)
    random_vs = rng.integers(269, 1 << 43, 65536, dtype=np.int64)
    directed_vs = np.array([1, 2, 268, 269, 270, 1 << 20, 1 << 28,
                            (1 << 43) - 1], dtype=np.int64)
    variances = np.concatenate((exact[5], random_vs, directed_vs))
    variances = variances[variances > 0]
    vectors = []
    valid = 0
    range_errors = 0
    for value in variances:
        reciprocal = rsqrt_lut_ref(int(value), tables, ADDRESS_BITS, FRACTION_BITS)
        error = int(reciprocal <= 0 or reciprocal > MAX_RSQRT_CODE)
        valid += int(not error)
        range_errors += error
        output = 0 if error else reciprocal
        vectors.append((int(value) << 20) | (output << 2) | error)
    for index in range(16):
        value = 268 + index
        vectors.append((value << 20) | 2)  # constant=1, R=0, error=0
    text = "".join(f"{value:016x}\n" for value in vectors)
    (OUT / "rsqrt_lut_cases.mem").write_text(text, encoding="ascii")
    metadata = {
        "status": "PASS", "contract": CONTRACT,
        "address_bits": ADDRESS_BITS, "fraction_bits": FRACTION_BITS,
        "entries_per_parity": (1 << ADDRESS_BITS) + 1,
        "total_table_bits": int(tables.size * 18),
        "cases": len(vectors), "nonconstant_cases": len(variances),
        "valid_nonconstant_cases": valid, "range_error_cases": range_errors,
        "constant_cases": 16, "expected_rtl_latency_cycles": 3,
        "expected_rtl_initiation_interval": 1,
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
