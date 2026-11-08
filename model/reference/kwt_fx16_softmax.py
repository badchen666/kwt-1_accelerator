# coding=utf-8
"""KWT-1 with bit-exact MXFP8 GEMMs and the S4 ACC65/FX16 Softmax path.

QK uses raw signed ACC65 results (no FP32 round trip), direct SQ8.8 RNE,
FX16 Softmax, and the resulting MXFP8 P blocks directly for PV.
Other GEMMs and host-side LN/GELU/bias operations reuse kwt_bitexact.
"""
import argparse
import json
import os
import sys
from pathlib import Path

import numba as nb
import numpy as np

ROOT = Path(__file__).resolve().parent
PROJECT_ROOT = ROOT.parents[1]
sys.path.insert(0, str(ROOT))

from kwt_bitexact import (  # noqa: E402
    EVAL, EXP_L, MANT_L, NAN_L, SIGN_L, WeightsMX, _f32, _gemm_f32,
    _pack_one, _q_act, _q_w, gemm_bits,
)
from kwt_golden import gelu_exact, layernorm, load_kwt1  # noqa: E402
from acc65_pack import acc65_to_fx16  # noqa: E402
from softmax_fx16 import EXP_TABLE, softmax_row  # noqa: E402

RESULTS = ROOT / "golden" / "phase3_results"
RESULTS.mkdir(parents=True, exist_ok=True)
S4_RESULTS = PROJECT_ROOT / "attention_top" / "sim" / "results"


@nb.njit(parallel=True, cache=True)
def _gemm_acc65_kernel(a_nb, a_S, b_nb, b_S, EXP_L, MANT_L, SIGN_L, NAN_L):
    """Raw v5 canonical ACC result, NaN and overflow; no FP32 pack."""
    M, nb_cnt, _ = a_nb.shape
    N = b_nb.shape[0]
    out = np.empty((M, N), dtype=np.int64)
    out_nan = np.empty((M, N), dtype=np.bool_)
    out_ovf = np.empty((M, N), dtype=np.bool_)
    for mn in nb.prange(M * N):
        m = mn // N
        n = mn % N
        acc = np.int64(0)
        nan_s = False
        ovf_s = False
        for j in range(nb_cnt):
            sa = a_S[m, j]
            sb = b_S[n, j]
            max_e = np.int8(0)
            for lane in range(32):
                ab = a_nb[m, j, lane]
                bb = b_nb[n, j, lane]
                if NAN_L[ab] or NAN_L[bb]:
                    nan_s = True
                if MANT_L[ab] != 0 and MANT_L[bb] != 0:
                    exponent = EXP_L[ab] + EXP_L[bb]
                    if exponent > max_e:
                        max_e = exponent
            block_sum = np.int64(0)
            for lane in range(32):
                ab = a_nb[m, j, lane]
                bb = b_nb[n, j, lane]
                ma = MANT_L[ab]
                mb = MANT_L[bb]
                if ma == 0 or mb == 0:
                    continue
                exponent = EXP_L[ab] + EXP_L[bb]
                value = np.int32(ma) * np.int32(mb) << 8
                shift = max_e - exponent
                if shift >= 16:
                    aligned = np.int32(1)
                else:
                    aligned = value >> shift
                    if (value & ((np.int32(1) << shift) - 1)) != 0:
                        aligned |= 1
                if SIGN_L[ab] ^ SIGN_L[bb] != 0:
                    block_sum -= aligned
                else:
                    block_sum += aligned
            if sa == 0xFF or sb == 0xFF:
                nan_s = True
            acc_exp = np.int64(max_e) + np.int64(sa) + np.int64(sb) - 282
            exp_diff = acc_exp + 32
            if exp_diff >= 0:
                if exp_diff > 41:
                    scaled = np.int64(0)
                    ovf_s = True
                else:
                    scaled = block_sum << exp_diff
            else:
                right = -exp_diff
                magnitude = -block_sum if block_sum < 0 else block_sum
                if right >= 64:
                    shifted = np.int64(1) if magnitude != 0 else np.int64(0)
                else:
                    shifted = magnitude >> right
                    if (magnitude & ((np.int64(1) << right) - 1)) != 0:
                        shifted |= 1
                scaled = -shifted if block_sum < 0 else shifted
            result = acc + scaled
            if (acc >= 0 and scaled >= 0 and result < 0) or \
                    (acc < 0 and scaled < 0 and result >= 0):
                ovf_s = True
            acc = result
        out[m, n] = acc
        out_nan[m, n] = nan_s
        out_ovf[m, n] = ovf_s
    return out, out_nan, out_ovf


def gemm_acc65(a_nb, a_S, b_nb, b_S):
    return _gemm_acc65_kernel(
        np.ascontiguousarray(a_nb), np.ascontiguousarray(a_S),
        np.ascontiguousarray(b_nb), np.ascontiguousarray(b_S),
        EXP_L, MANT_L, SIGN_L, NAN_L)


@nb.njit(cache=True)
def _rne_i64(numerator, denominator):
    sign = -1 if numerator < 0 else 1
    magnitude = -numerator if numerator < 0 else numerator
    quotient = magnitude // denominator
    remainder = magnitude % denominator
    if 2 * remainder > denominator or (2 * remainder == denominator and (quotient & 1)):
        quotient += 1
    return sign * quotient


@nb.njit(cache=True)
def _acc65_to_fx16_fast(raw, nan, ovf):
    fx = np.empty(raw.shape, dtype=np.int16)
    errors = np.zeros(raw.shape, dtype=np.uint8)
    threshold = np.int64(32768) << 27
    for row in range(raw.shape[0]):
        for col in range(raw.shape[1]):
            acc = raw[row, col]
            if nan[row, col] or ovf[row, col]:
                errors[row, col] = 1
                continue
            if acc == 0:
                fx[row, col] = 0
                continue
            magnitude = -acc if acc < 0 else acc
            if (acc > 0 and magnitude >= threshold) or magnitude > threshold:
                errors[row, col] = 2
                continue
            rounded = _rne_i64(magnitude, np.int64(1) << 27)
            if acc > 0 and rounded > 32767:
                rounded = 32767
            code = -rounded if acc < 0 else rounded
            if code < -32768 or code > 32767:
                errors[row, col] = 2
            else:
                fx[row, col] = code
    return fx, errors


@nb.njit(cache=True)
def _softmax_rows_fast(fx, exp_table):
    p_nb = np.empty((fx.shape[0], 4, 32), dtype=np.uint8)
    p_S = np.empty((fx.shape[0], 4), dtype=np.uint8)
    exp_values = np.empty(99, dtype=np.int64)
    probabilities = np.empty(128, dtype=np.int64)
    for row in range(fx.shape[0]):
        maximum = fx[row, 0]
        for col in range(1, 99):
            if fx[row, col] > maximum:
                maximum = fx[row, col]
        denominator = np.int64(0)
        for col in range(99):
            difference = np.int64(fx[row, col]) - np.int64(maximum)
            if difference <= -4096:
                value = np.int64(0)
            else:
                magnitude = -difference
                index = magnitude // 16
                fraction = magnitude % 16
                delta = exp_table[index + 1] - exp_table[index]
                value = exp_table[index] + _rne_i64(delta * fraction, np.int64(16))
            exp_values[col] = value
            denominator += value
        reciprocal = _rne_i64(np.int64(1) << 53, denominator)
        for col in range(128):
            if col < 99:
                probabilities[col] = _rne_i64(
                    exp_values[col] * reciprocal, np.int64(1) << 38)
            else:
                probabilities[col] = 0
        for kb in range(4):
            block_max = np.int64(0)
            for element in range(32):
                value = probabilities[kb * 32 + element]
                if value > block_max:
                    block_max = value
            if block_max == 0:
                scale = 127
            else:
                scale = 127
                for index in range(17):
                    if block_max * 512 <= 448 * (np.int64(1) << index):
                        scale = 103 + index
                        break
            p_S[row, kb] = scale
            for element in range(32):
                value = probabilities[kb * 32 + element]
                if value == 0 or scale < 103 or scale > 119:
                    p_nb[row, kb, element] = 0x80
                    continue
                normalized = value << (121 - scale)
                leading = 0
                temporary = normalized
                while temporary > 1:
                    temporary >>= 1
                    leading += 1
                if leading < 3:
                    p_nb[row, kb, element] = normalized
                else:
                    rounded = _rne_i64(normalized, np.int64(1) << (leading - 3))
                    exponent = leading - 2
                    if rounded == 16:
                        rounded = 8
                        exponent += 1
                    p_nb[row, kb, element] = exponent * 8 + rounded - 8
    return p_nb, p_S


def attention_fx16(q, k, v):
    """Return PV, SQ8.8 QK, and exact P MXFP8 blocks for one 99-token clip."""
    q_nb, q_S = _q_act(q)
    k_nb, k_S = _q_w(k.T)
    raw, nan, ovf = gemm_acc65(q_nb, q_S, k_nb, k_S)
    fx, errors = _acc65_to_fx16_fast(raw, nan, ovf)
    if np.any(errors):
        row, col = np.argwhere(errors != 0)[0]
        raise FloatingPointError(f"ACC65 to FX16 error {errors[row, col]} at {row},{col}")
    p_nb, p_S = _softmax_rows_fast(fx, np.asarray(EXP_TABLE, dtype=np.int64))
    vq = _q_w(v)
    attn = _f32(gemm_bits(p_nb, p_S, vq[0], vq[1])).astype(np.float64)
    return attn, fx, p_nb, p_S


def forward_fx16_batch(w, wmx, feats):
    B = feats.shape[0]
    x = _gemm_f32(feats.reshape(B * 98, 40), wmx.patch).reshape(B, 98, 64)
    x = x + w["patch_bias"]
    cls = np.broadcast_to(w["class_emb"], (B, 1, 64))
    x = np.concatenate([cls, x], axis=1) + w["pos_emb"]
    for index, lay in enumerate(w["layers"]):
        wq = wmx.layers[index]
        qkv = _gemm_f32(x.reshape(B * 99, 64), wq["wqkv"]).reshape(B, 99, 192)
        attn = np.empty((B, 99, 64), dtype=np.float64)
        for sample in range(B):
            q = qkv[sample, :, :64]
            k = qkv[sample, :, 64:128]
            v = qkv[sample, :, 128:]
            attn[sample], _, _, _ = attention_fx16(q, k, v)
        ao = _gemm_f32(attn.reshape(B * 99, 64), wq["wc"]).reshape(B, 99, 64)
        x1 = layernorm(x + ao + lay["bc"], lay["g1"], lay["be1"])
        hidden = _gemm_f32(x1.reshape(B * 99, 64), wq["w1"]).reshape(B, 99, 256)
        act = gelu_exact(hidden + lay["b1"])
        ffn = _gemm_f32(act.reshape(B * 99, 256), wq["w2"]).reshape(B, 99, 64)
        x = layernorm(x1 + ffn + lay["b2"], lay["g2"], lay["be2"])
    return _gemm_f32(x[:, 0], wmx.head) + w["head_bias"]


def cmd_check_raw():
    rng = np.random.default_rng(20261105)
    for case in range(8):
        a_nb = rng.integers(0, 256, (3, 4, 32), dtype=np.uint8)
        b_nb = rng.integers(0, 256, (5, 4, 32), dtype=np.uint8)
        a_nb[a_nb == 0x7F] = 0x7E
        b_nb[b_nb == 0x7F] = 0x7E
        a_S = rng.integers(90, 160, (3, 4), dtype=np.uint8)
        b_S = rng.integers(90, 160, (5, 4), dtype=np.uint8)
        acc, nan, ovf = gemm_acc65(a_nb, a_S, b_nb, b_S)
        expected = gemm_bits(a_nb, a_S, b_nb, b_S)
        actual = np.empty_like(expected)
        for row in range(3):
            for col in range(5):
                actual[row, col] = _pack_one(acc[row, col], nan[row, col], ovf[row, col])
        if not np.array_equal(actual, expected):
            raise AssertionError(f"raw ACC65 validation mismatch in case {case}")
    print("RAW_ACC65_CHECK PASS: 8 cases, 120 outputs bit-identical to gemm_bits")


def cmd_layer0():
    w = load_kwt1()
    wmx = WeightsMX(w)
    x = np.load(ROOT / "golden" / "activations" / "sample00_down_layer00_in.npy")
    lay = wmx.layers[0]
    q = _gemm_f32(x, lay["wq"])
    k = _gemm_f32(x, lay["wk"])
    v = _gemm_f32(x, lay["wv"])
    _, fx, p_nb, p_S = attention_fx16(q, k, v)
    expected_fx = np.fromfile(S4_RESULTS / "s4_qk_fx16.bin", dtype="<i2").reshape(99, 99)
    if not np.array_equal(fx, expected_fx):
        mismatch = int(np.count_nonzero(fx != expected_fx))
        raise AssertionError(f"layer-0 FX16 differs from RTL in {mismatch} elements")
    raw = (S4_RESULTS / "s4_p_entries.bin").read_bytes()
    code_bad = scale_bad = 0
    for row in range(99):
        rg, lane = divmod(row, 4)
        for kb in range(4):
            offset = (rg * 4 + kb) * 132
            data = np.frombuffer(raw[offset + lane * 32:offset + lane * 32 + 32], dtype=np.uint8)
            scale = raw[offset + 128 + lane]
            code_bad += int(np.count_nonzero(data != p_nb[row, kb]))
            scale_bad += int(scale != p_S[row, kb])
    if code_bad or scale_bad:
        raise AssertionError(f"layer-0 P mismatch: codes={code_bad}, scales={scale_bad}")
    result = {
        "status": "PASS", "qk_fx16_elements": 9801, "qk_mismatches": 0,
        "valid_p_codes": 99 * 4 * 32, "p_code_mismatches": 0,
        "valid_p_scales": 396, "p_scale_mismatches": 0,
        "input": "sample00_down_layer00_in.npy",
    }
    (RESULTS / "fx16_layer0_crosscheck.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))


def cmd_run(start, count, batch_size):
    w = load_kwt1()
    wmx = WeightsMX(w)
    all_feats = np.load(Path(EVAL) / "feats.npy")
    all_labels = np.load(Path(EVAL) / "labels.npy")
    e0 = np.load(ROOT / "golden" / "phase2_results" / "E0_logits.npy")
    feats = all_feats[start:start + count]
    labels = all_labels[start:start + count]
    count = len(feats)
    logits = np.empty((count, 12), dtype=np.float64)
    preds = np.empty(count, dtype=np.int64)
    correct = 0
    flips = 0
    for offset in range(0, count, batch_size):
        chunk = feats[offset:offset + batch_size]
        lg = forward_fx16_batch(w, wmx, chunk)
        logits[offset:offset + len(chunk)] = lg
        pr = lg.argmax(axis=1)
        preds[offset:offset + len(chunk)] = pr
        for j in range(len(chunk)):
            absolute = start + offset + j
            correct += int(pr[j] == labels[offset + j])
            flips += int(pr[j] != int(e0[absolute].argmax()))
        done = offset + len(chunk)
        print(f"[progress] {start + done}/{len(all_feats)} "
              f"chunk_acc={correct / done * 100:.4f}% flips={flips}", flush=True)
        np.savez(RESULTS / f"fx16_checkpoint_{start}_{start + count}.npz",
                 start=start, count=count, completed=done, logits=logits,
                 preds=preds, labels=labels, correct=correct, flips=flips)
    result = {
        "status": "COMPLETE", "start": start, "count": count,
        "correct": int(correct), "top1_percent": float(correct / count * 100),
        "flips_vs_e0": int(flips), "flip_percent": float(flips / count * 100),
        "batch_size": batch_size,
        "numerical_path": "raw ACC65 QK -> SQ8.8 -> FX16 Softmax -> MXFP8 P -> PV",
    }
    (RESULTS / f"fx16_result_{start}_{start + count}.json").write_text(
        json.dumps(result, indent=2) + "\n")
    np.savez(RESULTS / f"fx16_result_{start}_{start + count}.npz",
             logits=logits, preds=preds, labels=labels)
    print(json.dumps(result, indent=2), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("check-raw", "layer0", "run"))
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--n", type=int, default=16)
    parser.add_argument("--bs", type=int, default=4)
    args = parser.parse_args()
    if args.command == "check-raw":
        cmd_check_raw()
    elif args.command == "layer0":
        cmd_layer0()
    else:
        cmd_run(args.start, args.n, args.bs)


if __name__ == "__main__":
    main()
