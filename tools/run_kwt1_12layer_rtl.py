#!/usr/bin/env python3
"""Run all 12 KWT-1 Encoder layers with real RTL and RTL-chained activations.

Each layer uses the existing proven single-layer direct and E203 simulators.
The next layer's X is the previous layer's actual RTL LN2 Q8.8 output.  This is
an aggregate of 12 independent layer runs, not a single-doorbell continuous
12-layer scheduler.  Real firmware copies every layer's DTCM stream to shared
SRAM before the doorbell.  Testbench ITCM/DTCM initialization, patch projection
and the classifier head are outside the measured scope.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
ARCHIVE = WORKSPACE / "mxfp8_verification_archive"
SIM = ROOT / "sim"
INPUT_DIR = SIM / "data" / "kwt1_12layer"
RESULT_ROOT = Path(os.environ.get("KWT1_RESULT_ROOT", str(SIM / "results" / "kwt1_12layer")))
sys.path.insert(0, str(ARCHIVE))
from kwt_golden import load_kwt1  # noqa: E402


def q88_parameter(values):
    codes = np.rint(np.asarray(values, dtype=np.float64) * 256.0).astype(np.int16)
    return codes.astype(np.float32) / 256.0


def tensors_for_layer(weights, layer_index, x):
    layer = weights["layers"][layer_index]
    return [
        ("X", np.asarray(x, dtype=np.float32)),
        ("Wq", layer["wq"]), ("Wk", layer["wk"]),
        ("Wv", layer["wv"]), ("Wc", layer["wc"]),
        ("bc", np.asarray(layer["bc"], dtype=np.float32).reshape(1, 64)),
        ("g1_q88", q88_parameter(layer["g1"]).reshape(1, 64)),
        ("be1_q88", q88_parameter(layer["be1"]).reshape(1, 64)),
        ("W1", layer["w1"]),
        ("b1", np.asarray(layer["b1"], dtype=np.float32).reshape(1, 256)),
        ("W2", layer["w2"]),
        ("b2", np.asarray(layer["b2"], dtype=np.float32).reshape(1, 64)),
        ("b2_q88", q88_parameter(layer["b2"]).reshape(1, 64)),
        ("g2_q88", q88_parameter(layer["g2"]).reshape(1, 64)),
        ("be2_q88", q88_parameter(layer["be2"]).reshape(1, 64)),
    ]


def write_input(path, tensors):
    expected = {"X": (99, 64), "Wq": (64, 64), "Wk": (64, 64),
                "Wv": (64, 64), "Wc": (64, 64), "bc": (1, 64),
                "g1_q88": (1, 64), "be1_q88": (1, 64), "W1": (64, 256),
                "b1": (1, 256), "W2": (256, 64), "b2": (1, 64),
                "b2_q88": (1, 64), "g2_q88": (1, 64), "be2_q88": (1, 64)}
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("wb") as stream:
        stream.write(struct.pack("<4I", 0x4B575431, 1, 99, 64))
        stream.write(struct.pack("<I", len(tensors)))
        for name, tensor in tensors:
            assert tensor.shape == expected[name], (name, tensor.shape)
            stream.write(struct.pack("<32sII", name.encode("ascii"), *tensor.shape))
            stream.write(np.asarray(tensor, dtype="<f4").tobytes(order="C"))


def read_input(path):
    data = path.read_bytes()
    magic, version, rows, cols, count = struct.unpack_from("<5I", data)
    assert (magic, version, rows, cols) == (0x4B575431, 1, 99, 64)
    offset = 20
    tensors = []
    for _ in range(count):
        raw_name, height, width = struct.unpack_from("<32sII", data, offset)
        offset += 40
        name = raw_name.split(b"\0", 1)[0].decode("ascii")
        values = np.frombuffer(data, dtype="<f4", count=height * width,
                               offset=offset).reshape(height, width).copy()
        offset += height * width * 4
        tensors.append((name, values))
    assert offset == len(data)
    return tensors


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def prepare_inputs():
    weights = load_kwt1()
    x = np.load(ARCHIVE / "golden" / "activations" / "sample00_down_layer00_in.npy")
    INPUT_DIR.mkdir(parents=True, exist_ok=True)
    for layer in range(12):
        path = INPUT_DIR / f"layer{layer:02d}.bin"
        write_input(path, tensors_for_layer(weights, layer, x))
        print(f"PREPARE_LAYER {layer} input={path} sha256={sha256(path)}", flush=True)


def chain_next(layer, direct_dir):
    words = np.array([int(text, 16) for text in
                      (direct_dir / "ln2_y_q88.hex").read_text().split()], dtype=np.uint16)
    assert words.size == 100 * 64
    signed = words.view(np.int16).reshape(100, 64)[:99]
    next_x = signed.astype(np.float32) / 256.0
    next_path = INPUT_DIR / f"layer{layer + 1:02d}.bin"
    tensors = read_input(next_path)
    assert tensors[0][0] == "X"
    tensors[0] = ("X", next_x)
    write_input(next_path, tensors)
    print(f"RTL_CHAIN layer={layer}->${layer + 1} values={next_x.size} "
          f"range=[{float(next_x.min()):.6f},{float(next_x.max()):.6f}] "
          f"sha256={sha256(next_path)}".replace("->$", "->"), flush=True)


def wsl_path(path):
    text = str(path.resolve()).replace("\\", "/")
    if len(text) >= 2 and text[1] == ":":
        return "/mnt/" + text[0].lower() + text[2:]
    return text


def run_logged(command, log_path, env=None, wsl=False):
    log_path.parent.mkdir(parents=True, exist_ok=True)
    if wsl:
        exports = " ".join(f"{key}={shlex.quote(str(value))}" for key, value in (env or {}).items())
        quoted = " ".join(shlex.quote(str(item)) for item in command)
        script = f"cd {shlex.quote(wsl_path(SIM))} && {exports} {quoted}"
        command = ["wsl", "-d", "Ubuntu-22.04", "--", "bash", "-lc", script]
        env = None
    completed = subprocess.run(command, cwd=SIM, env=env, text=True,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    log_path.write_text(completed.stdout, encoding="utf-8")
    if completed.returncode:
        print(completed.stdout[-6000:], file=sys.stderr)
        raise RuntimeError(f"command failed ({completed.returncode}); see {log_path}")
    interesting = [line for line in completed.stdout.splitlines() if
                   "FULL_ENCODER RTL cycles" in line or "E203_CYCLES" in line or
                   "E203_RTL_ENCODER_2X2_PASS" in line or "INDEPENDENT_GOLDEN_PASS" in line]
    for line in interesting:
        print(line, flush=True)


def run_layer(layer):
    layer_dir = RESULT_ROOT / f"layer{layer:02d}"
    direct = layer_dir / "direct"
    image = layer_dir / "image"
    e203 = layer_dir / "e203"
    for directory in (direct, image, e203):
        directory.mkdir(parents=True, exist_ok=True)
    input_path = INPUT_DIR / f"layer{layer:02d}.bin"
    input_rel = input_path.relative_to(SIM).as_posix()
    direct_rel = direct.relative_to(SIM).as_posix()
    image_rel = image.relative_to(SIM).as_posix()
    e203_rel = e203.relative_to(SIM).as_posix()
    print(f"RUN_LAYER {layer} input_sha256={sha256(input_path)}", flush=True)

    run_logged(["build/verilator/Vdma_parallel_top", input_rel, f"{direct_rel}/summary.json"],
               layer_dir / "direct.log", env={"FULL_OUT_DIR": direct_rel}, wsl=True)
    local_env = os.environ.copy()
    local_env["FULL_RESULT_DIR"] = str(direct)
    local_env["FULL_INPUT"] = str(input_path)
    run_logged([sys.executable, str(ROOT / "tools" / "verify_full_encoder_results.py")],
               layer_dir / "verify.log", env=local_env)
    numeric = json.loads((direct / "independent_numeric_check.json").read_text(encoding="utf-8"))
    if numeric.get("status") != "PASS":
        raise RuntimeError(f"layer {layer} independent numeric check failed")
    if layer < 11:
        chain_next(layer, direct)

    run_logged(["build/e203_export/Vdma_parallel_top", input_rel, f"{image_rel}/unused.json"],
               layer_dir / "export.log", env={"FULL_OUT_DIR": image_rel}, wsl=True)
    run_logged(["build/e203/Vencoder_e203_top", image_rel, direct_rel, e203_rel],
               layer_dir / "e203.log", env={"E203_MAX_CYCLES": "2000000"}, wsl=True)
    e203_summary = json.loads((e203 / "summary.json").read_text(encoding="utf-8"))
    if e203_summary.get("status") != "E203_RTL_ENCODER_2X2_PASS":
        raise RuntimeError(f"layer {layer} E203 comparison failed")


def aggregate(start, stop):
    records = []
    for layer in range(start, stop):
        layer_dir = RESULT_ROOT / f"layer{layer:02d}"
        direct = json.loads((layer_dir / "direct" / "summary.json").read_text(encoding="utf-8"))
        numeric = json.loads((layer_dir / "direct" / "independent_numeric_check.json").read_text(encoding="utf-8"))
        e203 = json.loads((layer_dir / "e203" / "summary.json").read_text(encoding="utf-8"))
        records.append({
            "layer": layer,
            "input_sha256": sha256(INPUT_DIR / f"layer{layer:02d}.bin"),
            "direct_core_cycles": direct["single_encoder_cycles"],
            "direct_with_initial_x_wq_cycles": direct["single_encoder_with_initial_x_wq_cycles"],
            "e203_boot_to_doorbell_cycles": e203["boot_to_doorbell_cycles"],
            "e203_copy_first_to_last_cycles": e203["copy_first_to_last_cycles"],
            "e203_doorbell_to_done_cycles": e203["doorbell_to_done_cycles"],
            "e203_core_cycles": e203["core_cycles"],
            "e203_boot_to_complete_cycles": e203["boot_to_complete_cycles"],
            "e203_cpu_sram_writes": e203["cpu_sram_writes"],
            "dtcm_stream_bytes": e203["dtcm_stream_bytes"],
            "direct_numeric_status": numeric["status"],
            "e203_status": e203["status"],
        })
    totals = {key: sum(record[key] for record in records) for key in (
        "direct_core_cycles", "direct_with_initial_x_wq_cycles",
        "e203_boot_to_doorbell_cycles", "e203_copy_first_to_last_cycles",
        "e203_doorbell_to_done_cycles", "e203_core_cycles", "e203_boot_to_complete_cycles")}
    times = {key.replace("_cycles", "_microseconds_150mhz"): value / 150.0
             for key, value in totals.items()}
    complete = start == 0 and stop == 12 and len(records) == 12
    passed = all(record["direct_numeric_status"] == "PASS" and
                 record["e203_status"] == "E203_RTL_ENCODER_2X2_PASS" for record in records)
    result = {
        "status": "KWT1_12LAYER_RTL_PASS" if complete and passed else
                  ("PARTIAL_PASS" if passed else "FAIL"),
        "layers": records,
        "totals_cycles": totals,
        "totals_time": times,
        "total_cpu_sram_writes": sum(record["e203_cpu_sram_writes"] for record in records),
        "total_dtcm_stream_bytes": sum(record["dtcm_stream_bytes"] for record in records),
        "scope": "12 independent full-layer RTL runs; real E203 DTCM-to-shared-SRAM copy per layer; next X is previous RTL LN2 Q8.8",
        "not_included": [
            "single-doorbell continuous 12-layer descriptor/layer-state control",
            "testbench ITCM/DTCM initialization before CPU reset release",
            "patch projection, positional/class-token setup and classifier head",
        ],
        "primary_timing": "sum of measured E203 boot_to_complete cycles, including firmware DTCM copy and shared-SRAM writes",
    }
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    name = "summary.json" if complete else f"summary_{start:02d}_{stop:02d}.json"
    (RESULT_ROOT / name).write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"status": result["status"], "totals_cycles": totals,
                      "totals_time": times}, indent=2), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--start", type=int, default=0)
    parser.add_argument("--stop", type=int, default=12)
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--aggregate-only", action="store_true")
    args = parser.parse_args()
    if not (0 <= args.start < args.stop <= 12):
        parser.error("require 0 <= start < stop <= 12")
    if args.aggregate_only:
        aggregate(args.start, args.stop)
        return
    if args.start == 0:
        prepare_inputs()
    if args.prepare_only:
        return
    for layer in range(args.start, args.stop):
        run_layer(layer)
    aggregate(args.start, args.stop)


if __name__ == "__main__":
    main()
