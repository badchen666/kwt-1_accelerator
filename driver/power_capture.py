"""Normalize a native cold-task SAIF with the frozen four-core formatter."""
from argparse import ArgumentParser
import hashlib
import importlib.util
import json
from pathlib import Path
import re


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def normalize_with_formatter(folder, fmt, task, duration, *, source=None):
    """Apply the archived SAIF format adapter directly to a paired cold trace."""
    source = folder if source is None else source
    raw, origin = ((source / name).read_bytes().replace(b"\r\n", b"\n")
                   for name in ("activity.saif", "origin.saif"))
    stats = re.compile(rb"\((T0|T1|TZ|TX|TB|TC)\s+(\d+)\)")
    body, origin_body = (trace[trace.index(b"(INSTANCE "):] for trace in (raw, origin))
    if stats.sub(rb"(\1 N)", body) != stats.sub(rb"(\1 N)", origin_body):
        raise ValueError("Cold and origin SAIF trees have different signals")
    initial = iter(int(m[2]) for m in stats.finditer(origin))

    def correct(match):
        before = next(initial)
        if match[1] != b"TC":
            return match[0]
        toggles = int(match[2]) - before
        if toggles < 0:
            raise ValueError("Origin has excess transitions")
        return b"(TC %d)" % toggles

    text = stats.sub(correct, raw).decode("ascii")
    if next(initial, None) is not None:
        raise ValueError("Unmatched origin activity")
    for line in text.splitlines():
        values = {m[1]: int(m[2]) for m in stats.finditer(line.encode("ascii"))}
        if values and sum(values[k] for k in (b"T0", b"T1", b"TX", b"TZ")) != duration:
            raise ValueError("SAIF signal is outside the cold window")
    dut, = re.finditer(r"\(INSTANCE\s+dut(?=\s|\))", text)
    start = dut.start()
    depth = 0
    for m in re.finditer(r'\\.|"(?:\\.|[^"\\])*"|[()]', text[start:]):
        if m[0] == "(":
            depth += 1
        elif m[0] == ")":
            depth -= 1
            if depth == 0:
                stop = start + m.end()
                break
    else:
        raise ValueError("Unfinished DUT SAIF tree")
    subtree = text[start:stop].replace("(INSTANCE dut", "(INSTANCE e203_soc_top", 1)
    cropped = (text[:text.index("(INSTANCE ")] + subtree + "\n)\n").encode("ascii")
    normalized, _ = fmt.normalize_saif(cropped, date=f"C twelve-class cold task {task} 20261113")
    normalized = normalized.replace(b'(DESIGN "e203_soc_composed")', b'(DESIGN "e203_soc_top")')
    temporary = folder / "task.saif.partial"
    temporary.write_bytes(normalized)
    temporary.replace(folder / "task.saif")
    return dict(duration_ticks=duration, normalized_sha256=hashlib.sha256(normalized).hexdigest())


def gate_activity(source, log, duration, out):
    """Cross-check the SAIF clock toggles against the testbench edge counts."""
    rows = re.findall(r"^K64_ICG_CLOCK path=(\S+) edges=(\d+)$", log, re.M)
    if not rows:
        return
    if len({path for path, _ in rows}) != len(rows):
        raise ValueError("Duplicate K64 ICG edge records")

    def canonical(path):
        return path.strip('"').replace("\\", "").replace(".", "/")

    gates = {canonical(path.rsplit("/", 1)[0]): (path, int(count), {}) for path, count in rows}
    stack = []
    instance = re.compile(r"^(\s*)\(INSTANCE\s+(\S+)")
    pin = re.compile(r"^\s*\((enable|gclk)\s")
    with source.open(encoding="ascii") as stream:
        for line in stream:
            if match := instance.match(line):
                stack.append((len(match[1]), canonical(match[2])))
                continue
            if line.strip() == ")" and stack and len(line) - len(line.lstrip()) == stack[-1][0]:
                stack.pop()
                continue
            match = pin.match(line)
            if not match:
                continue
            target = gates.get("/".join(name for _, name in stack[1:]))
            if target is None:
                continue
            stats = {key: int(value) for key, value in re.findall(r"\((T0|T1|TC)\s+(\d+)\)", line)}
            pin_name = match[1]
            seen = target[2]
            if pin_name in seen or len(stats) != 3 or stats["T0"] + stats["T1"] != duration:
                raise ValueError(f"Invalid K64 SAIF clock data for {target[0]}/{pin_name}")
            seen[pin_name] = stats

    bindings = []
    for path, edges, pins in gates.values():
        if set(pins) != {"enable", "gclk"} or pins["gclk"]["TC"] != 2 * edges:
            raise ValueError(f"K64 clock binding disagrees with the cold edge count for {path}")
        enable, clock = pins["enable"], pins["gclk"]
        duration_ns = duration / 1_000_000
        bindings.append(f"{path} {enable['TC']/duration_ns:.12g} {enable['T1']/duration:.12g} "
                        f"{clock['TC']/duration_ns:.12g} {clock['T1']/duration:.12g}\n")
    out.write_text("".join(bindings), encoding="ascii")


def normalize(factory, power, regression, task, *, saif_format=None):
    task_name = f"task{task:02d}"
    source = power / f"native{task:02d}"
    folder = power / "cold_runs" / task_name
    folder.mkdir(parents=True, exist_ok=True)
    log = (source / "sim.log").read_text()
    expected = (regression / task_name / "sim.log").read_text()
    audit = {}
    for prefix in ("COLD_WINDOW", "K64_SOC_PASS"):
        run = re.findall(rf"^{prefix} (.*)$", log, re.M)
        baseline = re.findall(rf"^{prefix} (.*)$", expected, re.M)
        if len(run) != 1 or run != baseline:
            raise ValueError(f"Cold activity run differs from the native {task_name} replay at {prefix}")
        audit[prefix] = {key: int(value) for key, value in re.findall(r"(\w+)=(\d+)", run[0])}
    for prefix in ("K64_SRAM_TRAFFIC", "K64_WATERMARK", "K64_FIRST_Q", "K64_ICG_CLOCK"):
        pattern = rf"^{prefix} .*"
        if re.findall(pattern, log, re.M) != re.findall(pattern, expected, re.M):
            raise ValueError(f"Cold activity run differs from the native {task_name} replay at {prefix}")
    manifest = dict(SAIF_sha256=digest(source / "activity.saif"),
                    origin_sha256=digest(source / "origin.saif"), window=audit["COLD_WINDOW"])
    (folder / "verification.json").write_text(json.dumps(manifest, indent=2) + "\n")
    if saif_format is None:
        # The frozen worker reads its inputs from the cold-task directory.
        for name in ("activity.saif", "origin.saif"):
            target = (source / name).resolve(strict=True)
            link = folder / name
            if link.exists():
                if link.resolve() != target:
                    raise ValueError(f"Unexpected existing source at {link}")
            else:
                link.symlink_to(target)
        formatter = load_module("frozen_four_power_worker", factory).module()
        formatter.OUT = power

        def keep_raw(path, expected_sha):
            if digest(path) != expected_sha:
                raise ValueError(f"Raw activity was modified at {path}")
            return dict(path=str(path.resolve()), original_sha256=expected_sha, uncompressed_retained=True)

        formatter.archive_raw = keep_raw
        normalized = formatter.normalize(task)
    else:
        fmt = load_module("archived_saif_formatter", saif_format)
        normalized = normalize_with_formatter(folder, fmt, task, audit["COLD_WINDOW"]["duration_ticks"], source=source)
    if (normalized["normalized_sha256"] != digest(folder / "task.saif") or
            normalized["duration_ticks"] != audit["COLD_WINDOW"]["duration_ticks"]):
        raise ValueError("Prepared SAIF is inconsistent with the verified cold window")
    gate_activity(folder / "task.saif", log, normalized["duration_ticks"], folder / "k64_icg.tsv")
    if saif_format is not None:
        (folder / "normalization.json").write_text(json.dumps(normalized, indent=2) + "\n")


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    adapter = parser.add_mutually_exclusive_group(required=True)
    adapter.add_argument("--factory", type=Path)
    adapter.add_argument("--saif-format", type=Path, help="standalone frozen saif_format.py")
    parser.add_argument("--power", required=True, type=Path)
    parser.add_argument("--regression", required=True, type=Path)
    parser.add_argument("--task", required=True, type=int)
    args = parser.parse_args()
    normalize(args.factory, args.power, args.regression, args.task, saif_format=args.saif_format)
