import json
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
WEIGHTS = ROOT / "mxfp8_verification_archive" / "golden" / "weights"
PROFILE = ROOT / "_github_upload" / "kwt-1_accelerator" / "docs" / "history" / "20261023_encoder_operator_profile_v0" / "profile.json"
OUT = ROOT / "vxe_design" / "results" / "ln_fx16_input_parameter_audit.json"


def rne_shift(values, fractional):
    scaled = np.asarray(values, dtype=np.float64) * (1 << fractional)
    return np.rint(scaled).astype(np.int64)


records = {"gamma": [], "beta": []}
for kind in records:
    paths = sorted(
        path for path in WEIGHTS.glob(f"*__layernorm[12]__{kind}__.ATTRIBUTES__VARIABLE_VALUE.npy")
        if "OPTIMIZER_SLOT" not in path.name
    )
    if len(paths) != 24:
        raise RuntimeError(f"expected 24 {kind} arrays, found {len(paths)}")
    for path in paths:
        values = np.load(path).astype(np.float64)
        if values.shape != (64,):
            raise RuntimeError(f"unexpected shape {path.name}: {values.shape}")
        codes = rne_shift(values, 13)
        reconstructed = codes.astype(np.float64) / (1 << 13)
        records[kind].append({
            "file": path.name,
            "minimum": float(values.min()),
            "maximum": float(values.max()),
            "code_minimum": int(codes.min()),
            "code_maximum": int(codes.max()),
            "max_quantization_error": float(np.abs(reconstructed - values).max()),
            "out_of_s16f13_range": bool(np.any(codes < -32768) or np.any(codes > 32767)),
        })

profile = json.loads(PROFILE.read_text(encoding="utf-8"))
ln_stages = [value for key, value in profile["stages"].items() if "_ln" in key]
result = {
    "status": "input_and_parameter_range_audit_only",
    "profile_source": str(PROFILE.relative_to(ROOT)),
    "profile_samples": profile["samples"],
    "ln_stage_count": len(ln_stages),
    "ln_rows_per_stage": sorted(set(stage["rows"] for stage in ln_stages)),
    "input_range": {
        "minimum": min(stage["input_min"] for stage in ln_stages),
        "maximum": max(stage["input_max"] for stage in ln_stages),
    },
    "output_range": {
        "minimum": min(stage["output_min"] for stage in ln_stages),
        "maximum": max(stage["output_max"] for stage in ln_stages),
    },
    "variance_range": {
        "minimum": min(stage["variance_min"] for stage in ln_stages),
        "maximum": max(stage["variance_max"] for stage in ln_stages),
    },
    "zero_variance_rows_maximum_per_stage": max(stage["zero_variance_rows"] for stage in ln_stages),
    "proposed_input_output_format": {
        "name": "S16.F11",
        "range": [-16.0, 32767 / 2048],
        "resolution": 1 / 2048,
        "input_range_fits": min(stage["input_min"] for stage in ln_stages) >= -16 and max(stage["input_max"] for stage in ln_stages) < 16,
        "output_range_fits": min(stage["output_min"] for stage in ln_stages) >= -16 and max(stage["output_max"] for stage in ln_stages) < 16,
    },
    "parameter_format": {
        "name": "S16.F13",
        "range": [-4.0, 32767 / 8192],
        "resolution": 1 / 8192,
        "arrays_per_kind": 24,
        "all_fit": all(not row["out_of_s16f13_range"] for kind in records.values() for row in kind),
        "observed_ranges": {
            kind: {
                "minimum": min(row["minimum"] for row in rows),
                "maximum": max(row["maximum"] for row in rows),
                "max_quantization_error": max(row["max_quantization_error"] for row in rows),
            }
            for kind, rows in records.items()
        },
    },
    "detail": records,
    "not_proven": "This audit does not prove FX16 LayerNorm or full-network accuracy.",
}
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(json.dumps({key: value for key, value in result.items() if key != "detail"}, ensure_ascii=False, indent=2))
