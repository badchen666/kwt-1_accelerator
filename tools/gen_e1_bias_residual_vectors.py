#!/usr/bin/env python3
"""Generate independent golden vectors for encoder_bias_residual8."""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
REFERENCE = WORKSPACE / "_github_upload" / "kwt-1_accelerator" / "encoder_hw"
sys.path.insert(0, str(REFERENCE))
sys.path.insert(0, str(ROOT / "model"))
import fp32_add  # noqa: E402
from ln_fx16 import quantize_codes  # noqa: E402

OUT = ROOT / "vectors" / "e1_bias_residual"
OUT.mkdir(parents=True, exist_ok=True)


def staged(y, bias, residual):
    first, first_error = fp32_add.bits(y, bias)
    second, second_error = fp32_add.bits(first, residual)
    error = np.where(first_error != 0, first_error, second_error).astype(np.uint8)
    final = second.copy()
    fx = np.zeros(y.shape, dtype=np.uint16)
    for index in np.ndindex(y.shape):
        if error[index]:
            final[index] = 0
            continue
        try:
            code = int(quantize_codes(np.asarray(second[index]).view(np.float32), 11))
            fx[index] = code & 0xFFFF
        except ValueError:
            error[index] = 3
            final[index] = 0
    return first, final, fx, error


def append_beats(store, y, bias, residual, source):
    y = np.asarray(y, np.uint32).ravel()
    bias = np.asarray(bias, np.uint32).ravel()
    residual = np.asarray(residual, np.uint32).ravel()
    first, final, fx, error = staged(y, bias, residual)
    for start in range(0, len(y), 8):
        stop = min(start + 8, len(y))
        valid = (1 << (stop - start)) - 1
        for name, values, width in (
                ("y", y, 32), ("bias", bias, 32), ("residual", residual, 32),
                ("bias_sum", first, 32), ("fp32", final, 32), ("fx16", fx, 16),
                ("error", error, 2)):
            lane_values = np.zeros(8, dtype=np.uint64)
            lane_values[:stop-start] = values[start:stop].astype(np.uint64)
            packed = sum(int(value) << (lane * width) for lane, value in enumerate(lane_values))
            store[name].append(f"{packed:0{2*width}x}")
        store["lane_valid"].append(f"{valid:02x}")
        store["source"].append(source)


def main():
    store = {name: [] for name in
             ("y", "bias", "residual", "bias_sum", "fp32", "fx16", "error", "lane_valid", "source")}

    fixture = REFERENCE / "vectors" / "post_smoke" / "task0_input.hex"
    raw = np.array([int(line, 16) for line in fixture.read_text().split()], dtype=np.uint32)
    assert raw.size == 192 + 2 * 6336
    bias = raw[:64]
    pairs = raw[192:].reshape(6336, 2)
    append_beats(store, pairs[:, 0], np.tile(bias, 99), pairs[:, 1], "real_post_projected_bias_residual")

    smoke = REFERENCE / "vectors" / "fp32_add_smoke"
    a = np.array([int(line, 16) for line in (smoke / "a.hex").read_text().split()], dtype=np.uint32)
    b = np.array([int(line, 16) for line in (smoke / "b.hex").read_text().split()], dtype=np.uint32)
    residual = np.zeros_like(a)
    residual[::3] = np.uint32(0x3F800000)
    residual[1::3] = np.uint32(0xBF800000)
    append_beats(store, a, b, residual, "fp32_special_cross")

    # Directed S16.F11 ties, both signed range endpoints and overflow.
    special = np.array([
        -16.0, 32767 / 2048, 32767.49 / 2048, 32767.5 / 2048,
        32768.5 / 2048, -32768.5 / 2048, -32769.5 / 2048, 0.0,
        0.5 / 2048, 1.5 / 2048, 2.5 / 2048, -0.5 / 2048,
        -1.5 / 2048, -2.5 / 2048, 2**-140, 2**-138,
    ], dtype=np.float32)
    append_beats(store, special.view(np.uint32), np.zeros(16, np.uint32),
                 np.zeros(16, np.uint32), "fx16_rne_boundaries")

    count = len(store["y"])
    store["tag"] = [f"{0xE1000000 ^ index:08x}" for index in range(count)]
    store["last"] = ["1" if index == count - 1 else "0" for index in range(count)]
    for name, lines in store.items():
        if name != "source":
            (OUT / f"{name}.hex").write_text("\n".join(lines) + "\n", encoding="ascii")
    manifest = {
        "contract": "RNE_FP32(RNE_FP32(Y+bias)+residual)->S16.F11",
        "beats": count,
        "real_post_elements": 6336,
        "special_add_elements": len(a),
        "fx16_boundary_elements": len(special),
        "sources": {name: store["source"].count(name) for name in sorted(set(store["source"]))},
        "errors": {str(code): sum((int(value, 16) >> (lane * 2)) & 3 == code
                                  for value in store["error"] for lane in range(8))
                   for code in range(4)},
    }
    (OUT / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
