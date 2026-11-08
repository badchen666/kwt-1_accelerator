# coding=utf-8
"""N0/N1 runner for the Q8.8 online-statistics LayerNorm contract."""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

WORKSPACE = Path(__file__).resolve().parents[2]
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
MODEL = WORKSPACE / "vxe_design" / "model"
sys.path.insert(0, str(ARCHIVE))
sys.path.insert(0, str(MODEL))

from kwt_bitexact import EVAL, WeightsMX  # noqa: E402
from kwt_golden import layernorm, load_kwt1  # noqa: E402
from kwt_ln_fx16 import KWTFX16LayerNorm  # noqa: E402
from ln_q88_online import (  # noqa: E402
    CONTRACT, ERROR_NAMES, ln_q88, quantize_codes, self_test,
)

RESULTS = WORKSPACE / "vxe_design" / "results" / "network_q88"
TRAINING = WORKSPACE / "vxe_design" / "results" / "network" / "training1024"
RESULTS.mkdir(parents=True, exist_ok=True)
PARENT_NPZ = ARCHIVE / "golden" / "phase3_results" / "fx16_full_0_4445.npz"
OLD_LN_NPZ = RESULTS.parent / "network" / "ln_fx16_full_0_4445.npz"
E0_NPY = ARCHIVE / "golden" / "phase2_results" / "E0_logits.npy"
CHUNKS = [(0, 16), (16, 80), (80, 512), (512, 1024), (1024, 1536),
          (1536, 2048), (2048, 2560), (2560, 3072), (3072, 3584),
          (3584, 4096), (4096, 4445)]


def _save_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def prepare_ln_parameters(weights):
    parameters = []
    quantization = []
    for layer_index, layer in enumerate(weights["layers"]):
        for suffix in ("1", "2"):
            gamma_float = layer["g" + suffix]
            beta_float = layer["be" + suffix]
            gamma = quantize_codes(gamma_float, 8)
            beta = quantize_codes(beta_float, 8)
            parameters.append((gamma, beta))
            quantization.append({
                "ln_id": layer_index * 2 + int(suffix) - 1,
                "gamma_max_abs_error": float(np.max(np.abs(gamma.astype(np.float64) / 256.0 - gamma_float))),
                "beta_max_abs_error": float(np.max(np.abs(beta.astype(np.float64) / 256.0 - beta_float))),
                "gamma_min": float(gamma_float.min()), "gamma_max": float(gamma_float.max()),
                "beta_min": float(beta_float.min()), "beta_max": float(beta_float.max()),
            })
    return parameters, quantization


class KWTQ88LayerNorm(KWTFX16LayerNorm):
    def __init__(self, backend="numba", collect_stats=False):
        self.weights = load_kwt1()
        self.weights_mx = WeightsMX(self.weights)
        self.parameters, self.parameter_quantization = prepare_ln_parameters(self.weights)
        self.backend = backend
        self.collect_stats = collect_stats
        self.stats = []

    def _ln(self, x, ln_id):
        gamma, beta = self.parameters[ln_id]
        actual, auxiliary = ln_q88(x, gamma, beta, backend=self.backend)
        errors, sums, sumsqs, ds, vs, reciprocals, constants = auxiliary
        if np.any(errors):
            location = np.argwhere(errors != 0)[0]
            code = int(errors[tuple(location)])
            raise FloatingPointError(
                f"LN {ln_id} row {location.tolist()} error {ERROR_NAMES[code]}")
        if self.collect_stats:
            layer = self.weights["layers"][ln_id // 2]
            suffix = str(ln_id % 2 + 1)
            xq = quantize_codes(x, 8).astype(np.float64) / 256.0
            reference = layernorm(xq, layer["g" + suffix], layer["be" + suffix])
            error = np.abs(actual - reference)
            self.stats.append({
                "ln_id": int(ln_id),
                "rows": int(np.prod(x.shape[:-1])),
                "error_rows": int(np.count_nonzero(errors)),
                "input_min": float(xq.min()), "input_max": float(xq.max()),
                "reference_output_min": float(reference.min()),
                "reference_output_max": float(reference.max()),
                "fixed_output_min": float(actual.min()), "fixed_output_max": float(actual.max()),
                "variance_plus_epsilon_min": float(vs.min() / float(1 << 28)),
                "variance_plus_epsilon_max": float(vs.max() / float(1 << 28)),
                "reciprocal_min": float(reciprocals.min() / 2048.0),
                "reciprocal_max": float(reciprocals.max() / 2048.0),
                "constant_rows": int(np.count_nonzero(constants)),
                "max_abs_error_vs_fp64_ln_same_quantized_input": float(error.max()),
                "max_row_l1_error_vs_fp64_ln_same_quantized_input": float(error.sum(axis=-1).max()),
                "mean_abs_error_vs_fp64_ln_same_quantized_input": float(error.mean()),
            })
        return actual


def _source(source):
    if source == "training":
        return TRAINING / "feats.npy", TRAINING / "labels.npy"
    return Path(EVAL) / "feats.npy", Path(EVAL) / "labels.npy"


def run_range(source, start, count, batch_size, collect_stats=False):
    feature_path, label_path = _source(source)
    feats = np.load(feature_path)[start:start + count]
    labels = np.load(label_path)[start:start + count]
    count = len(feats)
    model = KWTQ88LayerNorm(backend="numba", collect_stats=collect_stats)
    logits = np.empty((count, 12), dtype=np.float64)
    for offset in range(0, count, batch_size):
        chunk = feats[offset:offset + batch_size]
        logits[offset:offset + len(chunk)] = model.forward(chunk)
        done = offset + len(chunk)
        np.savez(RESULTS / f"{source}_checkpoint_{start}_{start + count}.npz",
                 start=start, count=count, completed=done, logits=logits, labels=labels)
        print(f"[{source}] {start + done}/{len(np.load(label_path, mmap_mode='r'))}", flush=True)
    if not np.all(np.isfinite(logits)):
        raise FloatingPointError("non-finite logits")
    preds = logits.argmax(axis=1)
    result = {
        "status": "COMPLETE", "contract": CONTRACT, "source_split": source,
        "start": start, "count": count,
        "correct": int(np.count_nonzero(preds == labels)),
        "top1_percent": float(np.count_nonzero(preds == labels) / count * 100),
        "ln_stages": model.stats,
        "parameter_quantization": model.parameter_quantization,
    }
    np.savez(RESULTS / f"{source}_{start}_{start + count}.npz",
             logits=logits, preds=preds, labels=labels)
    _save_json(RESULTS / f"{source}_{start}_{start + count}.json", result)
    print(json.dumps({k: v for k, v in result.items()
                      if k not in ("ln_stages", "parameter_quantization")}, indent=2), flush=True)


def _aggregate(entries):
    grouped = {}
    for entry in entries:
        grouped.setdefault(entry["ln_id"], []).append(entry)
    stages = []
    for ln_id in sorted(grouped):
        items = grouped[ln_id]
        rows = sum(item["rows"] for item in items)
        stages.append({
            "ln_id": ln_id, "rows": rows,
            "error_rows": sum(item["error_rows"] for item in items),
            "input_min": min(item["input_min"] for item in items),
            "input_max": max(item["input_max"] for item in items),
            "reference_output_min": min(item["reference_output_min"] for item in items),
            "reference_output_max": max(item["reference_output_max"] for item in items),
            "fixed_output_min": min(item["fixed_output_min"] for item in items),
            "fixed_output_max": max(item["fixed_output_max"] for item in items),
            "variance_plus_epsilon_min": min(item["variance_plus_epsilon_min"] for item in items),
            "variance_plus_epsilon_max": max(item["variance_plus_epsilon_max"] for item in items),
            "constant_rows": sum(item["constant_rows"] for item in items),
            "max_abs_error": max(item["max_abs_error_vs_fp64_ln_same_quantized_input"] for item in items),
            "max_row_l1_error": max(item["max_row_l1_error_vs_fp64_ln_same_quantized_input"] for item in items),
            "mean_abs_error": sum(item["mean_abs_error_vs_fp64_ln_same_quantized_input"] * item["rows"] for item in items) / rows,
        })
    return stages


def summarize_training():
    entries = []
    logits, preds, labels = [], [], []
    for start, end in ((0, 512), (512, 1024)):
        data = json.loads((RESULTS / f"training_{start}_{end}.json").read_text(encoding="utf-8"))
        entries.extend(data["ln_stages"])
        arrays = np.load(RESULTS / f"training_{start}_{end}.npz")
        logits.append(arrays["logits"])
        preds.append(arrays["preds"])
        labels.append(arrays["labels"])
    stages = _aggregate(entries)
    logits = np.concatenate(logits)
    preds = np.concatenate(preds)
    labels = np.concatenate(labels)
    old = np.load(TRAINING / "ln_fx16_training_full.npz")
    correct = int(np.count_nonzero(preds == labels))
    old_correct = int(np.count_nonzero(old["preds"] == labels))
    error_rows = sum(stage["error_rows"] for stage in stages)
    ok = (len(stages) == 24 and error_rows == 0 and len(preds) == 1024 and
          np.all(np.isfinite(logits)) and np.array_equal(preds, logits.argmax(axis=1)))
    result = {
        "status": "PASS" if ok else "FAIL", "contract": CONTRACT,
        "samples": 1024, "source_split": "training", "correct": correct,
        "top1_percent": float(correct / 1024 * 100),
        "old_ln_top1_percent": float(old_correct / 1024 * 100),
        "prediction_flips_vs_old_ln": int(np.count_nonzero(preds != old["preds"])),
        "ln_stages": stages, "total_ln_rows": sum(stage["rows"] for stage in stages),
        "total_error_rows": error_rows,
        "global_max_abs_error": max(stage["max_abs_error"] for stage in stages),
        "global_max_row_l1_error": max(stage["max_row_l1_error"] for stage in stages),
    }
    np.savez(RESULTS / "training_full.npz", logits=logits, preds=preds, labels=labels)
    _save_json(RESULTS / "training_summary.json", result)
    print(json.dumps({k: v for k, v in result.items() if k != "ln_stages"}, indent=2))


def summarize_validation():
    logits, preds, labels, chunks = [], [], [], []
    for start, end in CHUNKS:
        arrays = np.load(RESULTS / f"validation_{start}_{end}.npz")
        if len(arrays["labels"]) != end - start:
            raise ValueError(f"wrong chunk length: {start}:{end}")
        logits.append(arrays["logits"])
        preds.append(arrays["preds"])
        labels.append(arrays["labels"])
        chunks.append({"start": start, "end": end,
                       "correct": int(np.count_nonzero(arrays["preds"] == arrays["labels"]))})
    logits = np.concatenate(logits)
    preds = np.concatenate(preds)
    labels = np.concatenate(labels)
    parent = np.load(PARENT_NPZ)
    e0 = np.load(E0_NPY)
    e0_preds = e0.argmax(axis=1)
    if len(preds) != 4445 or not np.array_equal(labels, parent["labels"]):
        raise ValueError("validation coverage or label order mismatch")
    correct = int(np.count_nonzero(preds == labels))
    parent_correct = int(np.count_nonzero(parent["preds"] == labels))
    e0_correct = int(np.count_nonzero(e0_preds == labels))
    flip_mask = preds != parent["preds"]
    result = {
        "status": "PASS" if (e0_correct - correct) / len(labels) * 100 <= 2.0 else "FAIL",
        "contract": CONTRACT, "samples": len(labels),
        "coverage": {"continuous": True, "duplicate_samples": 0, "missing_samples": 0},
        "q88_ln": {"correct": correct, "top1_percent": float(correct / len(labels) * 100)},
        "fx16_softmax_parent": {"correct": parent_correct,
                                "top1_percent": float(parent_correct / len(labels) * 100)},
        "e0": {"correct": e0_correct, "top1_percent": float(e0_correct / len(labels) * 100)},
        "added_ln_accuracy_drop_percentage_points": float((parent_correct - correct) / len(labels) * 100),
        "total_accuracy_drop_vs_e0_percentage_points": float((e0_correct - correct) / len(labels) * 100),
        "prediction_flips_vs_parent": int(np.count_nonzero(flip_mask)),
        "prediction_flips_vs_e0": int(np.count_nonzero(preds != e0_preds)),
        "flips_to_correct_vs_parent": int(np.count_nonzero(flip_mask & (preds == labels))),
        "flips_to_wrong_vs_parent": int(np.count_nonzero(flip_mask & (parent["preds"] == labels))),
        "flip_indices_vs_parent": np.flatnonzero(flip_mask).tolist(),
        "acceptance": {"total_drop_vs_e0_max_pp": 2.0},
        "chunks": chunks,
    }
    if OLD_LN_NPZ.exists():
        old = np.load(OLD_LN_NPZ)
        result["old_fx16_ln"] = {
            "correct": int(np.count_nonzero(old["preds"] == labels)),
            "prediction_flips": int(np.count_nonzero(preds != old["preds"])),
        }
    np.savez(RESULTS / "validation_full.npz", logits=logits, preds=preds, labels=labels,
             parent_preds=parent["preds"], e0_preds=e0_preds)
    _save_json(RESULTS / "validation_summary.json", result)
    print(json.dumps(result, indent=2))


def smoke(count):
    run_range("validation", 0, count, min(16, count), collect_stats=True)
    source = json.loads((RESULTS / f"validation_0_{count}.json").read_text(encoding="utf-8"))
    stages = _aggregate(source["ln_stages"])
    result = {
        "status": "PASS" if len(stages) == 24 and sum(s["error_rows"] for s in stages) == 0 else "FAIL",
        "contract": CONTRACT, "samples": count,
        "real_kwt_rows": sum(s["rows"] for s in stages), "ln_stages": stages,
        "serial_numba_bit_exact": None,
    }
    feats = np.load(Path(EVAL) / "feats.npy")[:1]
    fast = KWTQ88LayerNorm(backend="numba").forward(feats)
    serial = KWTQ88LayerNorm(backend="serial").forward(feats)
    result["serial_numba_bit_exact"] = bool(np.array_equal(fast, serial))
    result["status"] = "PASS" if result["status"] == "PASS" and result["serial_numba_bit_exact"] else "FAIL"
    _save_json(RESULTS / "n0_real_kwt_smoke.json", result)
    print(json.dumps({k: v for k, v in result.items() if k != "ln_stages"}, indent=2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("unit", "smoke", "training", "run", "summarize-training", "summarize"))
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--n", type=int, default=16)
    parser.add_argument("--bs", type=int, default=16)
    args = parser.parse_args()
    if args.command == "unit":
        print(json.dumps(self_test(), indent=2))
    elif args.command == "smoke":
        smoke(args.n)
    elif args.command == "training":
        run_range("training", args.start, args.n, args.bs, collect_stats=True)
    elif args.command == "run":
        run_range("validation", args.start, args.n, args.bs)
    elif args.command == "summarize-training":
        summarize_training()
    else:
        summarize_validation()


if __name__ == "__main__":
    main()
