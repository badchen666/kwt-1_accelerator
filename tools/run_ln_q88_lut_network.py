# coding=utf-8
"""Full-network accuracy regression for the normalized rsqrt LUT candidate."""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

WORKSPACE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "model"))
sys.path.insert(0, str(WORKSPACE / "vxe_design" / "tools"))

from ln_q88_online import ERROR_NAMES, ln_q88  # noqa: E402
from ln_q88_rsqrt_lut import CONTRACT, ln_q88_lut, make_lut  # noqa: E402
from run_ln_q88_network import (  # noqa: E402
    CHUNKS, E0_NPY, KWTQ88LayerNorm, PARENT_NPZ, _save_json, _source,
)


class KWTQ88LUTLayerNorm(KWTQ88LayerNorm):
    def __init__(self, address_bits=6, fraction_bits=12):
        super().__init__(backend="numba", collect_stats=False)
        self.address_bits = address_bits
        self.fraction_bits = fraction_bits
        self.tables = make_lut(address_bits)
        self.total_rows = 0
        self.total_y_values = 0
        self.y_mismatches = 0
        self.r_mismatches = 0
        self.max_y_abs_code_error = 0
        self.max_r_abs_code_error = 0
        self.seen_stages = set()

    def _ln(self, x, ln_id):
        gamma, beta = self.parameters[ln_id]
        actual, auxiliary = ln_q88_lut(
            x, gamma, beta, self.tables, self.address_bits, self.fraction_bits)
        exact, exact_auxiliary = ln_q88(x, gamma, beta, backend="numba")
        errors = auxiliary[0]
        if np.any(errors) or np.any(exact_auxiliary[0]):
            location = np.argwhere(errors != 0)[0] if np.any(errors) else np.argwhere(exact_auxiliary[0] != 0)[0]
            code = int(errors[tuple(location)]) if np.any(errors) else int(exact_auxiliary[0][tuple(location)])
            raise FloatingPointError(f"LN {ln_id} row {location.tolist()} error {ERROR_NAMES[code]}")
        actual_codes = np.rint(actual * 256.0).astype(np.int16)
        exact_codes = np.rint(exact * 256.0).astype(np.int16)
        y_error = np.abs(actual_codes.astype(np.int32) - exact_codes.astype(np.int32))
        r_error = np.abs(auxiliary[5].astype(np.int64) - exact_auxiliary[5].astype(np.int64))
        self.total_rows += int(errors.size)
        self.total_y_values += int(y_error.size)
        self.y_mismatches += int(np.count_nonzero(y_error))
        self.r_mismatches += int(np.count_nonzero(r_error))
        self.max_y_abs_code_error = max(self.max_y_abs_code_error, int(y_error.max()))
        self.max_r_abs_code_error = max(self.max_r_abs_code_error, int(r_error.max()))
        self.seen_stages.add(int(ln_id))
        return actual

    def numerical_metrics(self):
        return {
            "ln_stages_seen": len(self.seen_stages),
            "ln_rows": self.total_rows,
            "ln_y_values": self.total_y_values,
            "ln_y_mismatches_vs_exact_rsqrt": self.y_mismatches,
            "ln_y_mismatch_ratio": self.y_mismatches / self.total_y_values,
            "max_y_abs_code_error": self.max_y_abs_code_error,
            "rsqrt_mismatch_rows": self.r_mismatches,
            "max_r_abs_code_error": self.max_r_abs_code_error,
        }


def _base_chunks(source):
    if source == "training":
        return [(0, 512), (512, 1024)]
    return [(0, 512), (512, 1024), (1024, 2048), (2048, 3072),
            (3072, 4096), (4096, 4445)]


def _result_dir(address_bits, fraction_bits):
    path = WORKSPACE / "vxe_design" / "results" / "network_q88_lut" / f"a{address_bits}_f{fraction_bits}"
    path.mkdir(parents=True, exist_ok=True)
    return path


def run_range(source, start, count, batch_size, address_bits, fraction_bits):
    feature_path, label_path = _source(source)
    feats = np.load(feature_path)[start:start + count]
    labels = np.load(label_path)[start:start + count]
    count = len(feats)
    end = start + count
    model = KWTQ88LUTLayerNorm(address_bits, fraction_bits)
    logits = np.empty((count, 12), dtype=np.float64)
    result_dir = _result_dir(address_bits, fraction_bits)
    for chunk_start, chunk_end in _base_chunks(source):
        lo, hi = max(start, chunk_start), min(end, chunk_end)
        if lo >= hi:
            continue
        for offset in range(lo, hi, batch_size):
            batch_end = min(offset + batch_size, hi)
            logits[offset - start:batch_end - start] = model.forward(feats[offset - start:batch_end - start])
        np.savez(result_dir / f"{source}_checkpoint_{lo}_{hi}.npz",
                 start=lo, end=hi, logits=logits[lo - start:hi - start], labels=labels[lo - start:hi - start])
        print(f"[{source}-LUT-A{address_bits}] {hi}/{end}", flush=True)
    if not np.all(np.isfinite(logits)):
        raise FloatingPointError("non-finite logits")
    preds = logits.argmax(axis=1)
    exact = np.load(WORKSPACE / "vxe_design" / "results" / "network_q88" / f"{source}_full.npz")
    exact_preds = exact["preds"][start:end]
    exact_logits = exact["logits"][start:end]
    correct = int(np.count_nonzero(preds == labels))
    exact_correct = int(np.count_nonzero(exact_preds == labels))
    result = {
        "status": "PASS", "contract": CONTRACT, "source_split": source,
        "start": start, "samples": count, "correct": correct,
        "top1_percent": float(correct / count * 100),
        "exact_rsqrt_correct": exact_correct,
        "exact_rsqrt_top1_percent": float(exact_correct / count * 100),
        "accuracy_change_vs_exact_rsqrt_pp": float((exact_correct - correct) / count * 100),
        "prediction_flips_vs_exact_rsqrt": int(np.count_nonzero(preds != exact_preds)),
        "logits_max_abs_difference_vs_exact_rsqrt": float(np.max(np.abs(logits - exact_logits))),
        "address_bits": address_bits, "fraction_bits": fraction_bits,
        "entries_per_parity": (1 << address_bits) + 1,
        "total_table_bits": int(model.tables.size * 18),
        "numerics": model.numerical_metrics(),
    }
    np.savez(result_dir / f"{source}_{start}_{end}.npz", logits=logits, preds=preds,
             labels=labels, exact_preds=exact_preds)
    _save_json(result_dir / f"{source}_{start}_{end}.json", result)
    print(json.dumps(result, indent=2), flush=True)
    return result


def summarize(source, address_bits, fraction_bits):
    result_dir = _result_dir(address_bits, fraction_bits)
    logits, preds, labels, numeric_entries = [], [], [], []
    for start, end in _base_chunks(source):
        arrays = np.load(result_dir / f"{source}_{start}_{end}.npz")
        entry = json.loads((result_dir / f"{source}_{start}_{end}.json").read_text(encoding="utf-8"))
        if len(arrays["labels"]) != end - start:
            raise ValueError(f"wrong chunk length: {start}:{end}")
        logits.append(arrays["logits"])
        preds.append(arrays["preds"])
        labels.append(arrays["labels"])
        numeric_entries.append(entry["numerics"])
    logits = np.concatenate(logits)
    preds = np.concatenate(preds)
    labels = np.concatenate(labels)
    count = len(labels)
    exact = np.load(WORKSPACE / "vxe_design" / "results" / "network_q88" / f"{source}_full.npz")
    exact_preds, exact_logits = exact["preds"], exact["logits"]
    correct = int(np.count_nonzero(preds == labels))
    exact_correct = int(np.count_nonzero(exact_preds == labels))
    numerics = {
        "ln_stages_seen": max(item["ln_stages_seen"] for item in numeric_entries),
        "ln_rows": sum(item["ln_rows"] for item in numeric_entries),
        "ln_y_values": sum(item["ln_y_values"] for item in numeric_entries),
        "ln_y_mismatches_vs_exact_rsqrt": sum(item["ln_y_mismatches_vs_exact_rsqrt"] for item in numeric_entries),
        "max_y_abs_code_error": max(item["max_y_abs_code_error"] for item in numeric_entries),
        "rsqrt_mismatch_rows": sum(item["rsqrt_mismatch_rows"] for item in numeric_entries),
        "max_r_abs_code_error": max(item["max_r_abs_code_error"] for item in numeric_entries),
    }
    numerics["ln_y_mismatch_ratio"] = numerics["ln_y_mismatches_vs_exact_rsqrt"] / numerics["ln_y_values"]
    result = {
        "status": "PASS", "contract": CONTRACT, "source_split": source,
        "samples": count, "correct": correct,
        "top1_percent": float(correct / count * 100),
        "exact_rsqrt_correct": exact_correct,
        "exact_rsqrt_top1_percent": float(exact_correct / count * 100),
        "accuracy_change_vs_exact_rsqrt_pp": float((exact_correct - correct) / count * 100),
        "prediction_flips_vs_exact_rsqrt": int(np.count_nonzero(preds != exact_preds)),
        "logits_max_abs_difference_vs_exact_rsqrt": float(np.max(np.abs(logits - exact_logits))),
        "address_bits": address_bits, "fraction_bits": fraction_bits,
        "entries_per_parity": (1 << address_bits) + 1,
        "total_table_bits": int((2 * ((1 << address_bits) + 1)) * 18),
        "numerics": numerics,
    }
    if source == "validation":
        if count != 4445:
            raise ValueError("validation coverage is incomplete")
        e0 = np.load(E0_NPY)
        parent = np.load(PARENT_NPZ)
        e0_correct = int(np.count_nonzero(e0.argmax(axis=1) == labels))
        parent_correct = int(np.count_nonzero(parent["preds"] == labels))
        result.update({
            "e0_correct": e0_correct,
            "e0_top1_percent": float(e0_correct / count * 100),
            "total_accuracy_drop_vs_e0_pp": float((e0_correct - correct) / count * 100),
            "parent_correct": parent_correct,
            "accuracy_change_vs_parent_pp": float((parent_correct - correct) / count * 100),
            "prediction_flips_vs_parent": int(np.count_nonzero(preds != parent["preds"])),
            "acceptance": {"total_drop_vs_e0_max_pp": 2.0},
        })
        result["status"] = "PASS" if result["total_accuracy_drop_vs_e0_pp"] <= 2.0 else "FAIL"
    np.savez(result_dir / f"{source}_full.npz", logits=logits, preds=preds, labels=labels,
             exact_preds=exact_preds)
    _save_json(result_dir / f"{source}_summary.json", result)
    print(json.dumps(result, indent=2), flush=True)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", choices=("training", "validation"), default="training")
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--n", type=int, default=1024)
    parser.add_argument("--bs", type=int, default=16)
    parser.add_argument("--address-bits", type=int, default=6)
    parser.add_argument("--fraction-bits", type=int, default=12)
    parser.add_argument("--summarize", action="store_true")
    args = parser.parse_args()
    if args.summarize:
        result = summarize(args.source, args.address_bits, args.fraction_bits)
    else:
        result = run_range(args.source, args.start, args.n, args.bs,
                           args.address_bits, args.fraction_bits)
    if result["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
