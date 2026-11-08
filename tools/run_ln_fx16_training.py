# coding=utf-8
"""Regenerate the frozen 1024-sample training subset and run FX16 LN regression."""
import argparse
import hashlib
import json
import sys
from pathlib import Path

import numpy as np

WORKSPACE = Path(__file__).resolve().parents[2]
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
UPLOAD = WORKSPACE / "_github_upload" / "kwt-1_accelerator"
MANIFEST = UPLOAD / "software" / "artifacts" / "manifests" / "calibration.jsonl"
CALIBRATION = UPLOAD / "software" / "artifacts" / "calibration.json"
DATA = WORKSPACE / "data_speech_commands"
OUT = WORKSPACE / "vxe_design" / "results" / "network" / "training1024"
OUT.mkdir(parents=True, exist_ok=True)
sys.path.insert(0, str(ARCHIVE))

from kwt_ln_fx16 import CONTRACT, KWTFX16LayerNorm, _save_json  # noqa: E402


def array_hash(array):
    array = np.asarray(array)
    return hashlib.sha256(array.astype(array.dtype.newbyteorder("<")).tobytes(order="C")).hexdigest()


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_rows():
    return [json.loads(line) for line in MANIFEST.read_text(encoding="utf-8").splitlines()]


def cmd_prepare():
    # The archived runner expects a sibling repository; bind it explicitly to
    # this workspace without changing the archived source or model files.
    sys.path.insert(0, str(WORKSPACE / "keyword-transformer"))
    import run_kwt1
    run_kwt1.KWT1 = str(WORKSPACE / "keyword-transformer" /
                        "models_data_v2_12_labels" / "kwt1")
    read_wav_16k = run_kwt1.read_wav_16k
    from kwt_golden import _tf_frontend

    rows = load_rows()
    audio = []
    for row in rows:
        if row["generated_silence"]:
            waveform = np.zeros(16000, dtype=np.float32)
        else:
            path = DATA / row["relative_path"]
            if sha256(path) != row["source_file_sha256"]:
                raise ValueError(f"source WAV hash mismatch: {path}")
            waveform = read_wav_16k(str(path)).astype(np.float32)
        if array_hash(waveform) != row["waveform_sha256"]:
            raise ValueError(f"waveform hash mismatch: {row['sample_id']}")
        audio.append(waveform)
    audio = np.stack(audio)
    mfcc_fn, _, _ = _tf_frontend()
    features = np.empty((len(rows), 98, 40), dtype=np.float32)
    for start in range(0, len(rows), 32):
        chunk = audio[start:start + 32]
        count = len(chunk)
        if count < 32:
            chunk = np.concatenate([chunk, np.repeat(chunk[-1:], 32 - count, axis=0)])
        features[start:start + count] = mfcc_fn(chunk)[:count]
        print(f"[features] {start + count}/{len(rows)}", flush=True)
    labels = np.asarray([row["label_id"] for row in rows], dtype=np.int32)
    np.save(OUT / "feats.npy", features)
    np.save(OUT / "labels.npy", labels)
    np.save(OUT / "audio.npy", audio)
    (OUT / "sample_ids.json").write_text(
        json.dumps([row["sample_id"] for row in rows], indent=2) + "\n", encoding="utf-8")
    expected = json.loads(CALIBRATION.read_text(encoding="utf-8"))["tensors"]["mfcc"]
    actual = {
        "count": int(features.size), "min": float(features.min()),
        "max": float(features.max()), "mean": float(features.mean(dtype=np.float64)),
        "std": float(features.std(dtype=np.float64)),
        "nan_count": int(np.isnan(features).sum()),
        "inf_count": int(np.isinf(features).sum()),
    }
    comparisons = {key: {"actual": actual[key], "expected": expected[key],
                         "absolute_difference": abs(actual[key] - expected[key])}
                   for key in ("count", "min", "max", "mean", "std", "nan_count", "inf_count")}
    tolerances = {"min_max_abs": 0.000244140625,
                  "mean_abs": 1e-6, "std_abs": 1e-5}
    matched = (actual["count"] == expected["count"] and
               abs(actual["min"] - expected["min"]) <= tolerances["min_max_abs"] and
               abs(actual["max"] - expected["max"]) <= tolerances["min_max_abs"] and
               abs(actual["mean"] - expected["mean"]) <= tolerances["mean_abs"] and
               abs(actual["std"] - expected["std"]) <= tolerances["std_abs"] and
               actual["nan_count"] == 0 and actual["inf_count"] == 0)
    result = {
        "status": "PASS_WITH_DOCUMENTED_BACKEND_TOLERANCE" if matched else "FAIL",
        "bit_exact_to_old_feature_cache": False,
        "backend_tolerances": tolerances,
        "samples": len(rows), "manifest": str(MANIFEST),
        "manifest_sha256": sha256(MANIFEST),
        "audio_hashes_verified": len(rows),
        "generated_silence": sum(row["generated_silence"] for row in rows),
        "feature_shape": list(features.shape),
        "feature_sha256": array_hash(features),
        "mfcc_calibration_statistics_comparison": comparisons,
    }
    _save_json(OUT / "prepare.json", result)
    print(json.dumps(result, indent=2), flush=True)
    if not matched:
        raise AssertionError("regenerated MFCC statistics differ from frozen calibration")


def cmd_run(start, count, batch_size):
    features = np.load(OUT / "feats.npy")[start:start + count]
    labels = np.load(OUT / "labels.npy")[start:start + count]
    model = KWTFX16LayerNorm(backend="numba", collect_stats=True)
    logits = np.empty((len(features), 12), dtype=np.float64)
    for offset in range(0, len(features), batch_size):
        logits[offset:offset + batch_size] = model.forward(features[offset:offset + batch_size])
        print(f"[training] {start + offset + min(batch_size, len(features) - offset)}/1024", flush=True)
    if not np.all(np.isfinite(logits)):
        raise FloatingPointError("non-finite training logits")
    preds = logits.argmax(axis=1)
    result = {
        "status": "COMPLETE", "contract": CONTRACT,
        "start": start, "count": len(features),
        "correct": int(np.count_nonzero(preds == labels)),
        "ln_stage_calls": model.stats,
    }
    np.savez(OUT / f"ln_fx16_training_{start}_{start + len(features)}.npz",
             logits=logits, preds=preds, labels=labels)
    _save_json(OUT / f"ln_fx16_training_{start}_{start + len(features)}.json", result)
    print(json.dumps({key: value for key, value in result.items() if key != "ln_stage_calls"}, indent=2), flush=True)


def _aggregate(entries):
    grouped = {}
    for entry in entries:
        group = grouped.setdefault(entry["ln_id"], [])
        group.append(entry)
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
            "max_abs_error_vs_fp64_ln_same_input": max(item["max_abs_error_vs_fp64_ln_same_input"] for item in items),
            "max_row_l1_error_vs_fp64_ln_same_input": max(item["max_row_l1_error_vs_fp64_ln_same_input"] for item in items),
            "mean_abs_error_vs_fp64_ln_same_input": sum(item["mean_abs_error_vs_fp64_ln_same_input"] * item["rows"] for item in items) / rows,
        })
    return stages


def cmd_summarize():
    entries = []
    logits = []
    preds = []
    labels = []
    correct = 0
    for start, end in ((0, 512), (512, 1024)):
        path = OUT / f"ln_fx16_training_{start}_{end}.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        entries.extend(data["ln_stage_calls"])
        correct += data["correct"]
        arrays = np.load(OUT / f"ln_fx16_training_{start}_{end}.npz")
        logits.append(arrays["logits"])
        preds.append(arrays["preds"])
        labels.append(arrays["labels"])
    stages = _aggregate(entries)
    logits = np.concatenate(logits)
    preds = np.concatenate(preds)
    labels = np.concatenate(labels)
    error_rows = sum(stage["error_rows"] for stage in stages)
    ok = (len(stages) == 24 and error_rows == 0 and len(preds) == 1024 and
          np.all(np.isfinite(logits)) and np.array_equal(preds, logits.argmax(axis=1)))
    result = {
        "status": "PASS" if ok else "FAIL", "contract": CONTRACT,
        "samples": 1024, "source_split": "training",
        "correct": correct, "top1_percent": float(correct / 1024 * 100),
        "ln_stages": stages, "total_ln_rows": sum(stage["rows"] for stage in stages),
        "total_error_rows": error_rows,
        "global_max_abs_error": max(stage["max_abs_error_vs_fp64_ln_same_input"] for stage in stages),
        "global_max_row_l1_error": max(stage["max_row_l1_error_vs_fp64_ln_same_input"] for stage in stages),
        "comparison": "FP64 LayerNorm evaluated on the identical MXFP8/FX16-Softmax network input at each stage",
        "note": "Elementwise errors are diagnostics, not Q24 acceptance thresholds.",
    }
    np.savez(OUT / "ln_fx16_training_full.npz", logits=logits, preds=preds, labels=labels)
    _save_json(OUT / "ln_fx16_training_summary.json", result)
    print(json.dumps({key: value for key, value in result.items() if key != "ln_stages"}, indent=2), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("prepare", "run", "summarize"))
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--n", type=int, default=512)
    parser.add_argument("--bs", type=int, default=16)
    args = parser.parse_args()
    if args.command == "prepare":
        cmd_prepare()
    elif args.command == "run":
        cmd_run(args.start, args.n, args.bs)
    else:
        cmd_summarize()


if __name__ == "__main__":
    main()
