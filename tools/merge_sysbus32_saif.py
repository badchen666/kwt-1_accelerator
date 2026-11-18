#!/usr/bin/env python3
"""Merge disjoint sysbus32 SAIF windows and extract system power partitions."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import re

STAT = re.compile(r"\((T0|T1|TZ|TX|TB|TC) (\d+)\)")
DURATION = re.compile(r"\(DURATION (\d+)\)")


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def instance_block(text, name):
    matches = list(re.finditer(r"\(INSTANCE " + re.escape(name) + r"\n", text))
    if len(matches) != 1:
        raise AssertionError((name, len(matches)))
    begin = matches[0].start()
    depth = 0
    for pos in range(begin, len(text)):
        depth += (text[pos] == "(") - (text[pos] == ")")
        if depth == 0:
            return begin, pos + 1, text[begin:pos + 1]
    raise AssertionError("unterminated instance " + name)


def merge_full(paths, output):
    durations = []
    for path in paths:
        text = path.read_text()
        duration = int(DURATION.search(text).group(1))
        summary = json.loads((path.parent / "summary.json").read_text())
        if duration != summary["boot_to_complete_cycles"] * 6667:
            raise AssertionError((path, duration, summary["boot_to_complete_cycles"]))
        durations.append(duration)
    files = [path.open() for path in paths]
    checked = 0
    try:
        with output.open("w") as out:
            for number, lines in enumerate(itertools.zip_longest(*files), 1):
                if not all(line is not None for line in lines):
                    raise AssertionError((number, "line count mismatch"))
                first = lines[0]
                if DURATION.search(first):
                    out.write(DURATION.sub(f"(DURATION {sum(durations)})", first))
                    continue
                if STAT.search(first):
                    signature = STAT.sub("(<STAT>)", first)
                    if not all(STAT.sub("(<STAT>)", line) == signature for line in lines):
                        raise AssertionError(number)
                    totals = {}
                    for line, duration in zip(lines, durations):
                        values = {key: int(value) for key, value in STAT.findall(line)}
                        if sum(values.get(key, 0) for key in ("T0", "T1", "TZ", "TX")) != duration:
                            raise AssertionError(number)
                        for key, value in values.items():
                            totals[key] = totals.get(key, 0) + value
                    out.write(STAT.sub(lambda match: f"({match[1]} {totals[match[1]]})", first))
                    checked += 1
                else:
                    if not all(line == first for line in lines):
                        raise AssertionError((number, first))
                    out.write(first)
    finally:
        for stream in files:
            stream.close()
    return durations, checked


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--pattern", default="task*/layer*/full.saif")
    parser.add_argument("--expected", type=int, default=144)
    args = parser.parse_args()
    activity_root = (args.root / "activity").resolve()
    paths = sorted(activity_root.glob(args.pattern))
    if len(paths) != args.expected:
        raise AssertionError((len(paths), args.expected))
    prefix = f"activity_{args.expected}window"
    merged = args.root / f"{prefix}_full.saif"
    durations, checked = merge_full(paths, merged)
    text = merged.read_text()
    header = f'''(SAIFILE
(SAIFVERSION "2.0")
(DIRECTION "backward")
(DESIGN )
(DATE "matched real-E203 sysbus32 contest workload")
(VENDOR "Verilator")
(PROGRAM_NAME "verilated_saif")
(VERSION "5.052")
(DIVIDER / )
(TIMESCALE 1 ps)
(DURATION {sum(durations)})
'''
    outputs = {}
    for name, instance, design in (
        ("engine", "u_engine", "dma_parallel_top"),
        ("e203", "u_e203_cpu_top", "e203_cpu_top"),
        ("shared_sram", "u_shared_sram", "shared_sram_512kbyte"),
    ):
        _, _, body = instance_block(text, instance)
        body = body.replace(f"(INSTANCE {instance}\n", f"(INSTANCE {design}\n", 1)
        body = re.sub(r"(?<!\\)\[", r"\\[", body)
        body = re.sub(r"(?<!\\)\]", r"\\]", body)
        output = args.root / f"{prefix}_{name}.saif"
        output.write_text(header + " " + body + "\n)\n")
        outputs[name] = dict(path=str(output), sha256=sha256(output),
                             instance=instance, design=design)
    begin, end, _ = instance_block(text, "u_engine")
    control_text = text[:begin] + text[end:]
    begin, end, _ = instance_block(control_text, "u_e203_cpu_top")
    control_text = control_text[:begin] + control_text[end:]
    control_text = control_text.replace("(INSTANCE TOP\n", "(INSTANCE encoder_e203_top\n", 1)
    control_body = control_text[control_text.index(" (INSTANCE encoder_e203_top\n"):]
    control_body = re.sub(r"(?<!\\)\[", r"\\[", control_body)
    control_body = re.sub(r"(?<!\\)\]", r"\\]", control_body)
    control = args.root / f"{prefix}_control.saif"
    control.write_text(header + control_body)
    outputs["control"] = dict(path=str(control), sha256=sha256(control),
                              design="encoder_e203_top")
    manifest = dict(status="SYSBUS32_SAIF_MERGE_PASS", windows=args.expected,
                    duration_ps=sum(durations), cycles=sum(durations) // 6667,
                    checked_scalar_statistics=checked,
                    inputs=[dict(path=str(path), sha256=sha256(path)) for path in paths],
                    merged_full=dict(path=str(merged), sha256=sha256(merged)),
                    partitions=outputs,
                    shared_sram_hierarchy="u_engine/u_r2/u_shared_sram_sysbus/u_shared_sram",
                    method="Sum DURATION and T0/T1/TZ/TX/TB/TC at identical hierarchy paths.")
    (args.root / f"{prefix}_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps({key: value for key, value in manifest.items() if key != "inputs"}, indent=2))


if __name__ == "__main__":
    main()
