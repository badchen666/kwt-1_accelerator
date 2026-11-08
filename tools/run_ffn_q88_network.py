# coding=utf-8
"""Full KWT-1 regression for the integer Q8.8 FFN1/bias/GELU/MXFP8 path."""
import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np

WORKSPACE = Path(__file__).resolve().parents[2]
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
sys.path.insert(0, str(ARCHIVE))
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "model"))
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "tools"))

from kwt_bitexact import _f32, _gemm_f32, _q_act, gemm_bits  # noqa: E402
from kwt_fx16_softmax import attention_fx16, gemm_acc65  # noqa: E402
from ffn_q88_gelu import CONTRACT, ffn1_q88, self_test  # noqa: E402
from run_ln_q88_lut_network import KWTQ88LUTLayerNorm, _base_chunks, _source  # noqa: E402
from run_ln_q88_network import E0_NPY, _save_json  # noqa: E402

PARENT_NPZ = (WORKSPACE / "vxe_design" / "results" / "network_q88_lut" /
              "a6_f12" / "validation_full.npz")


class KWTFFNQ88(KWTQ88LUTLayerNorm):
    """Keep the accepted attention/LN path and replace only FFN1's epilogue."""

    def __init__(self, bias_mode="post", collect_stats=False):
        super().__init__(address_bits=6, fraction_bits=12)
        self.bias_mode = bias_mode
        self.collect_ffn_stats = collect_stats
        self.ffn_stats = []

    def _ffn(self, x1, layer, weights):
        rows = x1.reshape(-1, 64)
        a_codes, a_scales = _q_act(rows)
        raw, nan, overflow = gemm_acc65(
            a_codes, a_scales, weights["w1"][0], weights["w1"][1])
        activated, g_codes, g_scales, stats = ffn1_q88(
            raw, nan, overflow, layer["b1"],
            bias_mode=self.bias_mode, collect_stats=self.collect_ffn_stats)
        if self.collect_ffn_stats:
            generic_codes, generic_scales = _q_act(
                activated.astype(np.float64).reshape(-1, 256) / 256.0)
            stats["generic_mxfp8_code_mismatches"] = int(np.count_nonzero(
                generic_codes != g_codes.reshape(-1, 8, 32)))
            stats["generic_mxfp8_scale_mismatches"] = int(np.count_nonzero(
                generic_scales != g_scales.reshape(-1, 8)))
            self.ffn_stats.append(stats)
        output = _f32(gemm_bits(
            g_codes.reshape(-1, 8, 32), g_scales.reshape(-1, 8),
            weights["w2"][0], weights["w2"][1])).astype(np.float64)
        return output.reshape(x1.shape)

    def forward(self, feats):
        w = self.weights
        wmx = self.weights_mx
        batch = feats.shape[0]
        x = _gemm_f32(feats.reshape(batch * 98, 40), wmx.patch).reshape(batch, 98, 64)
        x = x + w["patch_bias"]
        cls = np.broadcast_to(w["class_emb"], (batch, 1, 64))
        x = np.concatenate([cls, x], axis=1) + w["pos_emb"]
        for index, layer in enumerate(w["layers"]):
            weights = wmx.layers[index]
            qkv = _gemm_f32(x.reshape(batch * 99, 64), weights["wqkv"]).reshape(batch, 99, 192)
            attn = np.empty((batch, 99, 64), dtype=np.float64)
            for sample in range(batch):
                q = qkv[sample, :, :64]
                k = qkv[sample, :, 64:128]
                v = qkv[sample, :, 128:]
                attn[sample], _, _, _ = attention_fx16(q, k, v)
            ao = _gemm_f32(attn.reshape(batch * 99, 64), weights["wc"]).reshape(batch, 99, 64)
            x1 = self._ln(x + ao + layer["bc"], index * 2)
            ffn = self._ffn(x1, layer, weights)
            x = self._ln(x1 + ffn + layer["b2"], index * 2 + 1)
        return _gemm_f32(x[:, 0], wmx.head) + w["head_bias"]


def _result_dir(bias_mode):
    path = WORKSPACE / "vxe_design" / "results" / "network_ffn_q88" / bias_mode
    path.mkdir(parents=True, exist_ok=True)
    return path


def _public_stats(stats):
    return {
        "bias_mode": stats["bias_mode"], "elements": stats["elements"],
        "conversion_errors": stats["conversion_errors"],
        "input_min": stats["input_min"], "input_max": stats["input_max"],
        "output_min": stats["output_min"], "output_max": stats["output_max"],
        "positive_tail_elements": stats["positive_tail_elements"],
        "negative_tail_elements": stats["negative_tail_elements"],
        "max_abs_gelu_error_same_q88_input": stats.get("max_abs_gelu_error_same_q88_input"),
        "mean_abs_gelu_error_same_q88_input": stats.get("mean_abs_gelu_error_same_q88_input"),
        "max_row_l1_gelu_error_same_q88_input": stats.get("max_row_l1_gelu_error_same_q88_input"),
        "generic_mxfp8_code_mismatches": stats.get("generic_mxfp8_code_mismatches"),
        "generic_mxfp8_scale_mismatches": stats.get("generic_mxfp8_scale_mismatches"),
    }


def run_range(source, start, count, batch_size, bias_mode, collect_stats=False, overwrite=False):
    feature_path, label_path = _source(source)
    feats = np.load(feature_path)[start:start + count]
    labels = np.load(label_path)[start:start + count]
    count = len(feats)
    end = start + count
    result_dir = _result_dir(bias_mode)
    output_stem = result_dir / f"{source}_{start}_{end}"
    if not overwrite and (output_stem.with_suffix(".json").exists() or
                          output_stem.with_suffix(".npz").exists()):
        raise FileExistsError(f"preserve completed result: {output_stem}; use --overwrite explicitly")
    model = KWTFFNQ88(bias_mode=bias_mode, collect_stats=collect_stats)
    logits = np.empty((count, 12), dtype=np.float64)
    started = time.monotonic()
    for chunk_start, chunk_end in _base_chunks(source):
        lo, hi = max(start, chunk_start), min(end, chunk_end)
        if lo >= hi:
            continue
        for offset in range(lo, hi, batch_size):
            batch_end = min(offset + batch_size, hi)
            logits[offset - start:batch_end - start] = model.forward(feats[offset - start:batch_end - start])
        np.savez(result_dir / f"{source}_checkpoint_{lo}_{hi}.npz",
                 start=lo, end=hi, logits=logits[lo - start:hi - start], labels=labels[lo - start:hi - start])
        print(f"[{source}-FFN-Q88-{bias_mode}] {hi}/{end}", flush=True)
    if not np.all(np.isfinite(logits)):
        raise FloatingPointError("non-finite logits")
    serial_batch_bit_exact = None
    if collect_stats:
        serial_model = KWTFFNQ88(bias_mode=bias_mode, collect_stats=False)
        serial_logits = serial_model.forward(feats[:1])
        serial_batch_bit_exact = bool(np.array_equal(serial_logits[0], logits[0]))
        if not serial_batch_bit_exact:
            raise AssertionError("serial and batched FFN Q8.8 logits differ")
    preds = logits.argmax(axis=1)
    result = {
        "status": "COMPLETE", "contract": CONTRACT, "source_split": source,
        "start": start, "samples": count, "bias_mode": bias_mode,
        "correct": int(np.count_nonzero(preds == labels)),
        "top1_percent": float(np.count_nonzero(preds == labels) / count * 100),
        "serial_batch_logits_bit_exact": serial_batch_bit_exact,
        "ffn_layers": [_public_stats(item) for item in model.ffn_stats],
        "elapsed_seconds": time.monotonic() - started,
    }
    np.savez(output_stem.with_suffix(".npz"), logits=logits, preds=preds, labels=labels)
    _save_json(output_stem.with_suffix(".json"), result)
    print(json.dumps({key: value for key, value in result.items() if key != "ffn_layers"}, indent=2), flush=True)
    return result


def _aggregate_stats(entries):
    if not entries:
        return {"layers_seen": 0}
    layers = []
    for layer_index in range(12):
        # Each entry stores 12 layers per batch; include every batch, not just the first.
        items = [item for entry in entries for item in entry[layer_index::12]]
        elements = sum(item["elements"] for item in items)
        record = {
            "layer": layer_index, "elements": elements,
            "conversion_errors": sum(item["conversion_errors"] for item in items),
            "input_min": min(item["input_min"] for item in items),
            "input_max": max(item["input_max"] for item in items),
            "output_min": min(item["output_min"] for item in items),
            "output_max": max(item["output_max"] for item in items),
            "positive_tail_elements": sum(item["positive_tail_elements"] for item in items),
            "negative_tail_elements": sum(item["negative_tail_elements"] for item in items),
            "generic_mxfp8_code_mismatches": sum(
                item["generic_mxfp8_code_mismatches"] or 0 for item in items),
            "generic_mxfp8_scale_mismatches": sum(
                item["generic_mxfp8_scale_mismatches"] or 0 for item in items),
        }
        measured = [item for item in items if item["max_abs_gelu_error_same_q88_input"] is not None]
        if measured:
            measured_elements = sum(item["elements"] for item in measured)
            record.update({
                "max_abs_gelu_error_same_q88_input": max(
                    item["max_abs_gelu_error_same_q88_input"] for item in measured),
                "mean_abs_gelu_error_same_q88_input": sum(
                    item["mean_abs_gelu_error_same_q88_input"] * item["elements"]
                    for item in measured) / measured_elements,
                "max_row_l1_gelu_error_same_q88_input": max(
                    item["max_row_l1_gelu_error_same_q88_input"] for item in measured),
            })
        layers.append(record)
    return {
        "layers_seen": len(layers), "layers": layers,
        "total_elements": sum(item["elements"] for item in layers),
        "total_conversion_errors": sum(item["conversion_errors"] for item in layers),
        "global_input_range": [min(item["input_min"] for item in layers),
                               max(item["input_max"] for item in layers)],
        "global_output_range": [min(item["output_min"] for item in layers),
                                max(item["output_max"] for item in layers)],
        "global_max_abs_gelu_error_same_q88_input": max(
            item["max_abs_gelu_error_same_q88_input"] for item in layers),
        "global_mean_abs_gelu_error_same_q88_input": sum(
            item["mean_abs_gelu_error_same_q88_input"] * item["elements"]
            for item in layers) / sum(item["elements"] for item in layers),
        "total_generic_mxfp8_code_mismatches": sum(item["generic_mxfp8_code_mismatches"] for item in layers),
        "total_generic_mxfp8_scale_mismatches": sum(item["generic_mxfp8_scale_mismatches"] for item in layers),
    }


def summarize(bias_mode):
    result_dir = _result_dir(bias_mode)
    logits, preds, labels, chunks, stats = [], [], [], [], []
    candidates = {}
    for path in result_dir.glob("validation_*.npz"):
        parts = path.stem.split("_")
        if len(parts) != 3 or parts[0] != "validation":
            continue
        try:
            start, end = int(parts[1]), int(parts[2])
        except ValueError:
            continue
        if 0 <= start < end <= 4445:
            candidates.setdefault(start, []).append((end, path))
    cursor = 0
    while cursor < 4445:
        options = candidates.get(cursor, [])
        if not options:
            raise FileNotFoundError(f"validation coverage gap starts at {cursor}")
        start = cursor
        end, array_path = max(options, key=lambda item: item[0])
        arrays = np.load(array_path)
        entry = json.loads(array_path.with_suffix(".json").read_text(encoding="utf-8"))
        if len(arrays["labels"]) != end - start or entry["samples"] != end - start:
            raise ValueError(f"wrong chunk length: {start}:{end}")
        if (entry["contract"] != CONTRACT or not entry["ffn_layers"] or
                len(entry["ffn_layers"]) % 12 != 0):
            raise ValueError(f"incomplete numeric statistics: {start}:{end}")
        bit_exact = entry["serial_batch_logits_bit_exact"] is True
        logits.append(arrays["logits"])
        preds.append(arrays["preds"])
        labels.append(arrays["labels"])
        chunks.append({"start": start, "end": end,
                       "correct": int(np.count_nonzero(arrays["preds"] == arrays["labels"])),
                       "serial_batch_logits_bit_exact": bit_exact})
        stats.append(entry["ffn_layers"])
        cursor = end
    logits = np.concatenate(logits)
    preds = np.concatenate(preds)
    labels = np.concatenate(labels)
    if len(labels) != 4445 or not np.array_equal(preds, logits.argmax(axis=1)):
        raise ValueError("validation coverage or prediction mismatch")
    parent = np.load(PARENT_NPZ)
    if not np.array_equal(labels, parent["labels"]):
        raise ValueError("label order differs from Q8.8 LUT LN parent")
    e0 = np.load(E0_NPY)
    e0_preds = e0.argmax(axis=1)
    correct = int(np.count_nonzero(preds == labels))
    parent_correct = int(np.count_nonzero(parent["preds"] == labels))
    e0_correct = int(np.count_nonzero(e0_preds == labels))
    count = len(labels)
    added_drop = float((parent_correct - correct) / count * 100)
    total_drop = float((e0_correct - correct) / count * 100)
    flip_mask = preds != parent["preds"]
    numerics = _aggregate_stats(stats)
    passed = (added_drop <= 0.2 and total_drop <= 2.0 and
              all(item["serial_batch_logits_bit_exact"] for item in chunks) and
              numerics["total_conversion_errors"] == 0 and
              numerics["total_generic_mxfp8_code_mismatches"] == 0 and
              numerics["total_generic_mxfp8_scale_mismatches"] == 0)
    result = {
        "status": "PASS" if passed else "FAIL", "contract": CONTRACT,
        "source_split": "validation", "samples": count, "bias_mode": bias_mode,
        "correct": correct, "top1_percent": float(correct / count * 100),
        "q88_lut_ln_parent_correct": parent_correct,
        "q88_lut_ln_parent_top1_percent": float(parent_correct / count * 100),
        "e0_correct": e0_correct, "e0_top1_percent": float(e0_correct / count * 100),
        "added_ffn_accuracy_drop_vs_parent_pp": added_drop,
        "total_accuracy_drop_vs_e0_pp": total_drop,
        "prediction_flips_vs_parent": int(np.count_nonzero(flip_mask)),
        "flips_to_correct_vs_parent": int(np.count_nonzero(flip_mask & (preds == labels))),
        "flips_to_wrong_vs_parent": int(np.count_nonzero(flip_mask & (parent["preds"] == labels))),
        "flip_indices_vs_parent": np.flatnonzero(flip_mask).tolist(),
        "prediction_flips_vs_e0": int(np.count_nonzero(preds != e0_preds)),
        "acceptance": {"added_ffn_drop_max_pp": 0.2, "total_drop_vs_e0_max_pp": 2.0,
                       "conversion_errors": 0, "generic_mxfp8_mismatches": 0,
                       "serial_batch_logits_bit_exact": True},
        "numerics": numerics, "chunks": chunks,
    }
    np.savez(result_dir / "validation_full.npz", logits=logits, preds=preds, labels=labels,
             parent_preds=parent["preds"], e0_preds=e0_preds)
    _save_json(result_dir / "validation_summary.json", result)
    print(json.dumps(result, indent=2), flush=True)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("unit", "run", "summarize"))
    parser.add_argument("--source", choices=("training", "validation"), default="validation")
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--n", type=int, default=16)
    parser.add_argument("--bs", type=int, default=16)
    parser.add_argument("--bias-mode", choices=("post", "pre"), default="post")
    parser.add_argument("--stats", action="store_true")
    parser.add_argument("--overwrite", action="store_true")
    args = parser.parse_args()
    if args.command == "unit":
        result = self_test()
        _save_json(_result_dir(args.bias_mode) / "unit.json", result)
        print(json.dumps(result, indent=2), flush=True)
        return
    if args.command == "summarize":
        result = summarize(args.bias_mode)
    else:
        result = run_range(args.source, args.start, args.n, args.bs,
                           args.bias_mode, args.stats, args.overwrite)
    if result["status"] not in ("COMPLETE", "PASS"):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
