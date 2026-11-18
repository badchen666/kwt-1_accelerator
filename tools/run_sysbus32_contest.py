#!/usr/bin/env python3
"""Run repeatable real-E203 32-bit-sysbus contest windows and optional SAIF capture."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "sim"
SOURCE = SIM / "results" / "sysbus32_kwt1_12layer"


def portable(path):
    path = Path(path).resolve()
    if os.name != "nt":
        return str(path)
    text = path.as_posix()
    return "/mnt/" + text[0].lower() + text[2:]


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def saif_duration(path):
    import re
    if not path.is_file() or path.stat().st_size < 1024:
        return None
    with path.open("rb") as stream:
        header = stream.read(4096)
        stream.seek(-16, os.SEEK_END)
        tail = stream.read()
    match = re.search(rb"\(DURATION (\d+)\)", header)
    return int(match.group(1)) if match and tail.rstrip().endswith(b")") else None


def vcd_duration(path):
    import re
    if not path.is_file() or path.stat().st_size < 1024:
        return None
    with path.open("rb") as stream:
        header = stream.read(1024 * 1024)
        stream.seek(-min(path.stat().st_size, 1024 * 1024), os.SEEK_END)
        tail = stream.read()
    timestamps = re.findall(rb"#(\d+)", tail)
    if b"$enddefinitions" not in header or not timestamps:
        return None
    return int(timestamps[-1])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--simulator", type=Path,
                        default=SIM / "build/e203_cpu_copy_sysbus/Vencoder_e203_top")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--source", type=Path, default=SOURCE,
                        help="Validated layer image/direct reference root")
    parser.add_argument("--task-start", type=int, default=0)
    parser.add_argument("--task-stop", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--pipeline", action="store_true")
    parser.add_argument("--prefix-descriptors", type=int, default=1)
    parser.add_argument("--prefix-data-end", type=lambda text: int(text, 0), default=0x14000)
    parser.add_argument("--saif", action="store_true")
    parser.add_argument("--vcd", action="store_true")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    if not (0 <= args.task_start < args.task_stop <= 12):
        parser.error("require 0 <= task-start < task-stop <= 12")
    if not 1 <= args.jobs <= 16:
        parser.error("require 1 <= jobs <= 16")
    simulator = args.simulator.resolve()
    source_root = args.source.resolve()
    if not 1 <= args.prefix_descriptors <= 132:
        parser.error("require 1 <= prefix-descriptors <= 132")
    firmware_name = "e203_cpu_copy_pipeline.hex" if args.pipeline else "e203_cpu_copy_wfi.hex"
    firmware = (SIM / "firmware" / firmware_name).resolve()
    result_name = "sysbus32_contest_pipeline" if args.pipeline else "sysbus32_contest"
    output = (args.output or (SIM / "results" / result_name)).resolve()
    output.mkdir(parents=True, exist_ok=True)
    if not simulator.is_file():
        raise FileNotFoundError(simulator)

    def capture(task, layer):
        source = source_root / f"layer{layer:02d}"
        out = output / "activity" / f"task{task:02d}" / f"layer{layer:02d}"
        out.mkdir(parents=True, exist_ok=True)
        summary_path = out / "summary.json"
        saif_path = out / "full.saif"
        vcd_path = out / "full.vcd"
        old = json.loads(summary_path.read_text(encoding="utf-8")) if summary_path.exists() else None
        expected_duration = old["boot_to_complete_cycles"] * 6667 if old else None
        need_run = (args.force or old is None
                    or (args.saif and saif_duration(saif_path) != expected_duration)
                    or (args.vcd and vcd_duration(vcd_path) != expected_duration))
        if need_run:
            env = os.environ.copy()
            env.update(CPU_COPY_MODE="range_pipeline" if args.pipeline else "range_overlap",
                       COPY_SLOT_WORDS="832", CPU_COPY_FIRMWARE=portable(firmware),
                       COPY_HOST_PIPELINE="1", E203_MAX_CYCLES="8000000")
            if args.pipeline:
                env.update(COPY_PREFIX_DESCRIPTORS=str(args.prefix_descriptors),
                           COPY_PREFIX_DATA_END=hex(args.prefix_data_end))
            if args.saif:
                env["POWER_SAIF"] = portable(saif_path)
            if args.vcd:
                env["SIM_VCD"] = portable(vcd_path)
                env["SIM_VCD_DEPTH"] = "1"
            command = [portable(simulator), portable(source / "image"),
                       portable(source / "direct"), portable(out)]
            if os.name == "nt":
                names = ("CPU_COPY_MODE", "COPY_SLOT_WORDS", "CPU_COPY_FIRMWARE",
                         "COPY_HOST_PIPELINE", "E203_MAX_CYCLES", "POWER_SAIF",
                         "SIM_VCD", "SIM_VCD_DEPTH",
                         "COPY_PREFIX_DESCRIPTORS", "COPY_PREFIX_DATA_END")
                exports = " ".join(f"{name}={shlex.quote(env[name])}"
                                   for name in names if name in env)
                command = ["wsl", "-d", "Ubuntu-22.04", "--", "bash", "-lc",
                           "cd " + shlex.quote(portable(SIM)) + " && " + exports + " " +
                           " ".join(shlex.quote(part) for part in command)]
            with (out / "run.log").open("w", encoding="utf-8") as log:
                completed = subprocess.run(command, cwd=SIM, env=env, stdout=log,
                                           stderr=subprocess.STDOUT, text=True)
            if completed.returncode:
                raise RuntimeError(f"simulation failed; see {out / 'run.log'}")
        summary = json.loads(summary_path.read_text(encoding="utf-8"))
        if args.vcd:
            expected_vcd_duration = summary["boot_to_complete_cycles"] * 6667
            actual_vcd_duration = vcd_duration(vcd_path)
            if actual_vcd_duration == expected_vcd_duration - 1:
                # Verilator may omit an empty final time point. Add only the explicit
                # window-end marker; all recorded signal transitions remain unchanged.
                with vcd_path.open("ab") as stream:
                    stream.write(f"#{expected_vcd_duration}\n".encode("ascii"))
            elif actual_vcd_duration != expected_vcd_duration:
                raise RuntimeError(f"incomplete VCD: {vcd_path}")
        if summary.get("status") != "E203_RTL_ENCODER_2X2_PASS":
            raise RuntimeError(f"task {task} layer {layer}: {summary.get('status')}")
        for name in ("ln1_y_mismatches", "ln1_entry_data_mismatches",
                     "ln1_entry_scale_mismatches", "ln2_y_mismatches",
                     "ln2_entry_data_mismatches", "ln2_entry_scale_mismatches"):
            if summary.get(name) != 0:
                raise RuntimeError(f"task {task} layer {layer}: {name}={summary.get(name)}")
        record = dict(task=task, layer=layer, **summary)
        if args.saif:
            duration = saif_duration(saif_path)
            if duration != summary["boot_to_complete_cycles"] * 6667:
                raise RuntimeError(f"incomplete SAIF: {saif_path}")
            record["saif_duration_ps"] = duration
            record["saif_sha256"] = sha256(saif_path)
        if args.vcd:
            duration = vcd_duration(vcd_path)
            if duration != summary["boot_to_complete_cycles"] * 6667:
                raise RuntimeError(f"incomplete VCD: {vcd_path}")
            record["vcd_duration_ps"] = duration
            record["vcd_sha256"] = sha256(vcd_path)
        print(f"SYSBUS32_WINDOW_PASS task={task} layer={layer} "
              f"cycles={summary['boot_to_complete_cycles']}", flush=True)
        return record

    windows = [(task, layer) for task in range(args.task_start, args.task_stop)
               for layer in range(12)]
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        records = list(pool.map(lambda window: capture(*window), windows))
    for task in range(args.task_start, args.task_stop):
        task_records = [item for item in records if item["task"] == task]
        task_cycles = sum(item["boot_to_complete_cycles"] for item in task_records)
        task_summary = dict(status="SYSBUS32_TASK_12LAYER_PASS", task=task,
                            total_cycles=task_cycles,
                            total_ms_150mhz=task_cycles / 150000.0,
                            throughput_task_s=150e6 / task_cycles,
                            layers=task_records)
        (output / f"task{task:02d}.json").write_text(
            json.dumps(task_summary, indent=2) + "\n", encoding="utf-8")

    total = sum(item["boot_to_complete_cycles"] for item in records)
    tasks = args.task_stop - args.task_start
    result = dict(status="SYSBUS32_CONTEST_PASS", tasks=tasks, layers_per_task=12,
                  valid_windows=len(records), total_cycles=total,
                  total_seconds_150mhz=total / 150e6,
                  throughput_task_s=150e6 * tasks / total,
                  average_task_cycles=total / tasks,
                  timing="Union of disjoint boot-to-complete windows; DTCM copies included.",
                  records=records)
    name = f"capture_{args.task_start:02d}_{args.task_stop:02d}.json"
    (output / name).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in result.items() if key != "records"}, indent=2))


if __name__ == "__main__":
    main()
