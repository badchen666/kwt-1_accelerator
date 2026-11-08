#!/usr/bin/env python3
"""Independently verify E1 staged FP32 and S16.F11 results from RTL dumps."""
import json
import struct
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
sys.path.insert(0, str(WORKSPACE / "_github_upload" / "kwt-1_accelerator" / "encoder_hw"))
sys.path.insert(0, str(ROOT / "model"))
import fp32_add  # noqa: E402
from ln_fx16 import quantize_codes  # noqa: E402

OUT = ROOT / "results" / "encoder_post_e1"


def load_input(path):
    data = path.read_bytes()
    magic, version, rows, cols, count = struct.unpack_from("<5I", data)
    assert (magic, version, rows, cols) == (0x4B575431, 1, 99, 64)
    offset = 20
    tensors = {}
    for _ in range(count):
        name_raw, height, width = struct.unpack_from("<32sII", data, offset)
        offset += 40
        name = name_raw.split(b"\0", 1)[0].decode("ascii")
        tensors[name] = np.frombuffer(data, dtype="<u4", count=height * width, offset=offset).reshape(height, width).copy()
        offset += height * width * 4
    assert offset == len(data)
    return tensors


def read_words(name):
    return np.array([int(line, 16) for line in (OUT / name).read_text().split()], dtype=np.uint32)


def main():
    tensors = load_input(ROOT / "data" / "kwt1_layer0_e1.bin")
    system = json.loads((OUT / "summary.json").read_text(encoding="utf-8"))
    if system.get("status") != "SYSTEM_PASS_PENDING_MXE_GOLDEN":
        raise RuntimeError("RTL system checks did not pass; independent verification is not sufficient")
    sys.path.insert(0, str(WORKSPACE / "mxfp8_verification_archive"))
    from kwt_bitexact import gemm_bits

    a_codes = np.fromfile(OUT / "a_mxfp8_codes.bin", dtype=np.uint8).reshape(99, 2, 32)
    a_scales = np.fromfile(OUT / "a_mxfp8_scales.bin", dtype=np.uint8).reshape(99, 2)
    wc_codes = np.fromfile(OUT / "wc_mxfp8_codes.bin", dtype=np.uint8).reshape(64, 2, 32)
    wc_scales = np.fromfile(OUT / "wc_mxfp8_scales.bin", dtype=np.uint8).reshape(64, 2)
    expected_wc = gemm_bits(a_codes, a_scales, wc_codes, wc_scales).ravel()
    wc = read_words("wc_fp32.hex")
    actual_first = read_words("r1_bias_sum.hex")
    actual_final = read_words("r1_fp32.hex")
    actual_fx = np.array([int(line, 16) for line in (OUT / "r1_fx16.hex").read_text().split()], dtype=np.uint16)
    actual_error = np.array([int(line) for line in (OUT / "r1_error.hex").read_text().split()], dtype=np.uint8)
    bias = np.broadcast_to(tensors["bc"].ravel(), (99, 64)).ravel()
    residual = tensors["X"].ravel()
    expected_first, first_error = fp32_add.bits(wc, bias)
    expected_final, second_error = fp32_add.bits(expected_first, residual)
    expected_error = np.where(first_error != 0, first_error, second_error).astype(np.uint8)
    expected_fx = np.zeros(6336, dtype=np.uint16)
    range_errors = 0
    for index in range(6336):
        if expected_error[index]:
            expected_final[index] = 0
            continue
        try:
            expected_fx[index] = int(quantize_codes(expected_final[index].view(np.float32), 11)) & 0xFFFF
        except ValueError:
            expected_error[index] = 3
            expected_final[index] = 0
            range_errors += 1
    result = {
        "status": "PASS",
        "elements": 6336,
        "a_real_blocks": system.get("a_real_blocks"),
        "a_entries": system.get("a_entries"),
        "wc_bit_mismatches": int(np.count_nonzero(wc != expected_wc)),
        "bias_sum_bit_mismatches": int(np.count_nonzero(actual_first != expected_first)),
        "final_fp32_bit_mismatches": int(np.count_nonzero(actual_final != expected_final)),
        "fx16_bit_mismatches": int(np.count_nonzero(actual_fx != expected_fx)),
        "error_code_mismatches": int(np.count_nonzero(actual_error != expected_error)),
        "nonzero_error_codes": int(np.count_nonzero(actual_error)),
        "range_errors": range_errors,
        "r1_dma_readback_bit_exact": system.get("r1_dma_readback_bit_exact"),
        "e1_output_beats": system.get("e1_output_beats"),
        "tile_drops": system.get("tile_drops"),
        "e1_wc_and_drain_cycles": system.get("e1_wc_and_drain_cycles"),
        "wc_golden": "kwt_bitexact.gemm_bits: v5 jam-align, 64-bit stream accumulation and FP32 RNE pack",
        "r1_golden": "FADD-F32-RNE-GRS3-v0 twice; independent S16.F11 magnitude-RNE",
    }
    required_zero = ("wc_bit_mismatches", "bias_sum_bit_mismatches", "final_fp32_bit_mismatches",
                     "fx16_bit_mismatches", "error_code_mismatches", "nonzero_error_codes", "tile_drops")
    if (any(result[key] for key in required_zero)
            or result["a_real_blocks"] != 198 or result["a_entries"] != 50
            or result["r1_dma_readback_bit_exact"] != 1 or result["e1_output_beats"] != 792):
        result["status"] = "FAIL"
    (OUT / "independent_numeric_check.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2))
    if result["status"] != "PASS":
        raise SystemExit(2)


if __name__ == "__main__":
    main()
