from pathlib import Path
import numpy as np

root = Path(__file__).resolve().parents[1]
result = root / "results" / "encoder_full"
codes = np.fromfile(result / "g_mxfp8_codes.bin", dtype=np.uint8).reshape(99, 8, 32)
scales = np.fromfile(result / "g_mxfp8_scales.bin", dtype=np.uint8).reshape(99, 8)
print("scale min/max/unique", scales.min(), scales.max(), np.unique(scales)[:30])
print("zero codes", np.count_nonzero((codes & 0x7f) == 0), "/", codes.size)
for row, block in [(0, 0), (0, 1), (1, 0), (32, 0), (64, 0), (98, 7)]:
    print("actual", row, block, "scale", scales[row, block], "codes", codes[row, block].tolist())

golden_path = root / "sim" / "vectors" / "ffn1_q88" / "ffn1_real_golden.npz"
if golden_path.exists():
    golden = np.load(golden_path)
    print("golden keys", golden.files)
    for key in golden.files:
        value = golden[key]
        print(key, value.shape, value.dtype)
        if "scale" in key and value.size == 792:
            reference = value.reshape(99, 8)
            print("scale mismatches vs standalone", np.count_nonzero(reference != scales))
        if "code" in key and value.size == 25344:
            reference = value.reshape(99, 8, 32)
            print("code mismatches vs standalone", np.count_nonzero(reference != codes))

    import sys
    workspace = root.parent
    sys.path.insert(0, str(root / "tools"))
    import verify_full_encoder_results as verification
    gemm_acc65 = verification.gemm_acc65
    ffn1_q88 = verification.ffn1_q88
    x1_codes = np.fromfile(result / "x1_mxfp8_codes.bin", dtype=np.uint8).reshape(99, 2, 32)
    x1_scales = np.fromfile(result / "x1_mxfp8_scales.bin", dtype=np.uint8).reshape(99, 2)
    w1_codes = np.fromfile(result / "w1_mxfp8_codes.bin", dtype=np.uint8).reshape(256, 2, 32)
    w1_scales = np.fromfile(result / "w1_mxfp8_scales.bin", dtype=np.uint8).reshape(256, 2)
    raw, nan, overflow = gemm_acc65(x1_codes, x1_scales, w1_codes, w1_scales)
    print("raw mismatches vs standalone", np.count_nonzero(raw != golden["raw"]))
    zero_raw = np.zeros_like(raw)
    _, zero_codes, zero_scales, _ = ffn1_q88(
        zero_raw, nan, overflow, golden["bias"].astype(np.float64) / 256.0, bias_mode="post")
    print("row0 vs bias-only code mismatches", np.count_nonzero(codes[0] != zero_codes[0]))
    print("row0 vs bias-only scale mismatches", np.count_nonzero(scales[0] != zero_scales[0]))
    tensors = verification.load_tensors()
    expected_activated, expected_codes, expected_scales, _ = ffn1_q88(
        raw, nan, overflow, tensors["b1"].view(np.float32), bias_mode="post")
    code_mismatch = np.argwhere(codes != expected_codes)
    scale_mismatch = np.argwhere(scales != expected_scales)
    print("current code mismatches", len(code_mismatch), "/", codes.size)
    print("current scale mismatches", len(scale_mismatch), "/", scales.size)
    if len(scale_mismatch):
        row, block = scale_mismatch[0]
        print("first current scale", row, block, scales[row, block], expected_scales[row, block])
    if len(code_mismatch):
        row, block, column = code_mismatch[0]
        print("first current code", row, block, column, codes[row, block, column], expected_codes[row, block, column])
        print("actual row block", codes[row, block].tolist())
        print("expected row block", expected_codes[row, block].tolist())
    for chunk in range(2):
        words = [int(text, 16) for text in (result / f"ffn1_rtl_raw_c{chunk}.hex").read_text().split()]
        signed = [(word & ((1 << 64) - 1)) - ((word >> 64) << 64) for word in words]
        actual_raw = np.asarray(signed, dtype=np.int64).reshape(8, 64, 4, 4).transpose(0, 2, 1, 3).reshape(32, 256)
        expected_raw = raw[chunk * 32:(chunk + 1) * 32]
        mismatch = np.argwhere(actual_raw != expected_raw)
        print("chunk", chunk, "raw mismatches vs current golden", len(mismatch))
        if len(mismatch):
            row, col = mismatch[0]
            print("first raw", row, col, actual_raw[row, col], expected_raw[row, col])
        activated_words = np.asarray([int(text, 16) for text in (
            result / f"ffn1_rtl_raw_c{chunk}_activated.hex").read_text().split()], dtype=np.uint16)
        actual_activated = activated_words.reshape(8, 128, 4, 2).transpose(0, 2, 1, 3).reshape(32, 256)
        actual_activated = actual_activated.astype(np.int32) - ((actual_activated.astype(np.int32) & 0x8000) << 1)
        expected_chunk = expected_activated[chunk * 32:(chunk + 1) * 32].astype(np.int32)
        mismatch = np.argwhere(actual_activated != expected_chunk)
        print("chunk", chunk, "activated mismatches vs current golden", len(mismatch))
        if len(mismatch):
            row, col = mismatch[0]
            print("first activated", row, col, actual_activated[row, col], expected_chunk[row, col])
