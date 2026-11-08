from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vxe_design" / "tools"))
import verify_full_encoder_results as v

tensors = v.load_tensors()
r = v.RESULT
x = np.fromfile(r / "x1_mxfp8_codes.bin", dtype=np.uint8).reshape(99, 2, 32)
xs = np.fromfile(r / "x1_mxfp8_scales.bin", dtype=np.uint8).reshape(99, 2)
w = np.fromfile(r / "w1_mxfp8_codes.bin", dtype=np.uint8).reshape(256, 2, 32)
ws = np.fromfile(r / "w1_mxfp8_scales.bin", dtype=np.uint8).reshape(256, 2)
raw, nan, overflow = v.gemm_acc65(x, xs, w, ws)
gelu, _, _, _ = v.ffn1_q88(raw, nan, overflow, tensors["b1"].view(np.float32), bias_mode="post")
raw_padded = np.zeros((100, 256), dtype=np.int64)
raw_padded[:99] = raw
gelu_padded = np.zeros((100, 256), dtype=np.int16)
gelu_padded[:99] = gelu
specs = [(f"c{chunk}", chunk * 8, 8) for chunk in range(2)]
specs += [(f"rg{group}", group, 1) for group in range(16, 25)]
for suffix, first_group, groups in specs:
    words = np.asarray([int(text, 16) for text in (r / f"ffn1_rtl_raw_{suffix}_activated.hex").read_text().split()], dtype=np.uint16)
    actual = words.reshape(groups, 128, 4, 2).transpose(0, 2, 1, 3).reshape(groups * 4, 256)
    actual = actual.astype(np.int32) - ((actual.astype(np.int32) & 0x8000) << 1)
    start = first_group * 4
    expected = gelu_padded[start:start + groups * 4].astype(np.int32)
    mismatch = np.argwhere(actual != expected)
    print(suffix, "mismatches", len(mismatch))
    if len(mismatch):
        row, col = mismatch[0]
        print(" first", row + start, col, "actual", actual[row, col], "expected", expected[row, col])
        print(" actual row", actual[row, :32].tolist())
        print(" expect row", expected[row, :32].tolist())
