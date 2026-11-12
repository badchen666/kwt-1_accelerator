#!/usr/bin/env python3
"""Capture the contest workload: 12 tasks, each containing 12 full Encoder layers.

Every layer is an independently launched real-E203 run.  The measured window is
boot release through accepted completion, so host->DTCM, firmware DTCM->shared
SRAM copies, descriptor processing and result completion are all included.
Reset and testbench preparation occur before the SAIF window and are excluded.
"""
from common import *
import argparse
import re

DURATION = re.compile(r"\(DURATION (\d+)\)")
NAME = "contest_ppa_20261112"


def capture_layer(sim, task, layer, force=False):
    out = ROOT / NAME / "activity" / f"task{task:02d}" / f"layer{layer:02d}"
    out.mkdir(parents=True, exist_ok=True)
    summary_path = out / "summary.json"
    saif_path = out / "full.saif"
    if not force and summary_path.exists() and saif_path.exists():
        summary = json.loads(summary_path.read_text())
    else:
        env = dict(firmware_env(), POWER_SAIF=str(saif_path),
                   CPU_COPY_FIRMWARE=str(ROOT / "combined/firmware_wfi.hex"))
        run([sim, BASE / f"layer{layer:02d}/image", BASE / f"layer{layer:02d}/direct", out],
            out / "run.log", env=env)
        summary = json.loads(summary_path.read_text())
    assert summary["status"] == "E203_RTL_ENCODER_2X2_PASS", (task, layer, summary["status"])
    assert summary["firmware_words"] == 379 and summary["boot_to_complete_cycles"] == 177901
    assert summary["cpu_copy_bytes"] == 88425, (task, layer, summary["cpu_copy_bytes"])
    assert summary["cpu_copy_writes"] == 23409, (task, layer, summary["cpu_copy_writes"])
    duration = int(DURATION.search(saif_path.read_text()).group(1))
    cycles = summary["boot_to_complete_cycles"]
    assert duration == cycles * 6667, (task, layer, duration, cycles)
    record = dict(task=task, layer=layer, **summary,
                  saif_duration_ps=duration,
                  saif_sha256=sha(saif_path),
                  output_sha256=sha(out / "ln2_y_q88.hex"))
    (out / "capture_record.json").write_text(json.dumps(record, indent=2) + "\n")
    return record


def write_status(stage, **kwargs):
    status("contest_ppa", stage, **kwargs)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--sim", type=Path, default=ROOT / "final/build/Vencoder_e203_top")
    parser.add_argument("--task-start", type=int, default=0)
    parser.add_argument("--task-stop", type=int, default=12)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    assert args.sim.is_file(), args.sim
    assert 0 <= args.task_start < args.task_stop <= 12
    records = []
    try:
        for task in range(args.task_start, args.task_stop):
            task_records = []
            for layer in range(12):
                write_status("CAPTURING", task=task, layer=layer, completed_layers=len(records))
                task_records.append(capture_layer(args.sim, task, layer, args.force))
                records.extend(task_records[-1:])
                partial = ROOT / NAME / f"capture_task{task:02d}_partial.json"
                partial.write_text(json.dumps(task_records, indent=2) + "\n")
            task_cycles = sum(x["boot_to_complete_cycles"] for x in task_records)
            task_summary = dict(
                status="CONTEST_TASK_12LAYER_PASS", task=task,
                layers=task_records, total_cycles=task_cycles,
                total_ms_150mhz=task_cycles / 150000.0,
                equivalent_task_s=150e6 / task_cycles,
                input_policy="Repeat the same validated twelve-layer workload for each contest repetition.")
            (ROOT / NAME / f"task{task:02d}.json").write_text(json.dumps(task_summary, indent=2) + "\n")
            write_status("TASK_PASS", task=task, total_cycles=task_cycles)
        total = sum(x["boot_to_complete_cycles"] for x in records)
        summary = dict(status="CONTEST_CAPTURE_PARTIAL_PASS" if len(records) < 144 else "CONTEST_12TASK_CAPTURE_PASS",
                       tasks=args.task_stop - args.task_start, layers_per_task=12,
                       valid_windows=len(records), total_cycles=total,
                       total_seconds_150mhz=total / 150e6,
                       throughput_task_s=150e6 * (args.task_stop - args.task_start) / total,
                       records=records,
                       timing="Union of 12*12 disjoint boot-to-complete windows; reset/preparation excluded.",
                       workload="The same validated twelve-layer input sequence repeated for each task.")
        (ROOT / NAME / f"capture_{args.task_start:02d}_{args.task_stop:02d}.json").write_text(
            json.dumps(summary, indent=2) + "\n")
        write_status("COMPLETED", valid_windows=len(records), total_cycles=total)
    except Exception as exc:
        write_status("FAILED", error=repr(exc), completed_layers=len(records))
        raise


if __name__ == "__main__":
    main()
