#!/usr/bin/env python3
"""Normalize VCS mapped-ICG SAIF and sum disjoint or repeated windows."""
from argparse import ArgumentParser
from decimal import Decimal
from hashlib import sha256
from itertools import zip_longest
from pathlib import Path
import json
import re

DURATION = re.compile(r"\(DURATION (\d+(?:\.\d+)?)\)")
STAT = re.compile(r"\((T0|T1|TZ|TX|TB|TC|IG) (\d+)\)")
PREFIX = "(INSTANCE tb\n   (INSTANCE dut\n"


def normalize_text(text: str) -> str:
    if "(INSTANCE dma_parallel_top\n" in text:
        return text
    if text.count(PREFIX) != 1:
        raise ValueError("unexpected VCS SAIF hierarchy")
    text = text.replace(PREFIX, "(INSTANCE dma_parallel_top\n", 1)
    lines = text.splitlines(keepends=True)
    if len(lines) < 5 or lines[-1].strip() != ")":
        raise ValueError("truncated SAIF")
    # Two instance openings collapse to one, so remove exactly one instance
    # closer while retaining the dma_parallel_top and SAIFILE closers.
    return "".join(lines[:-2] + lines[-1:])


def merge(inputs: list[Path], output: Path) -> dict:
    texts = [normalize_text(path.read_text()) for path in inputs]
    durations = [Decimal(DURATION.search(text).group(1)) for text in texts]
    files = [text.splitlines(keepends=True) for text in texts]
    checked = 0
    with output.open("w") as out:
        for number, lines in enumerate(zip_longest(*files), 1):
            if any(line is None for line in lines):
                raise ValueError(f"line count mismatch at {number}")
            first = lines[0]
            if DURATION.search(first):
                total = sum(durations)
                rendered = str(int(total)) if total == int(total) else str(total)
                out.write(DURATION.sub(f"(DURATION {rendered})", first))
                continue
            if STAT.search(first):
                signature = STAT.sub("(<STAT>)", first)
                if any(STAT.sub("(<STAT>)", line) != signature for line in lines):
                    raise ValueError(f"hierarchy mismatch at {number}")
                totals = {}
                for line in lines:
                    for key, value in STAT.findall(line):
                        totals[key] = totals.get(key, 0) + int(value)
                out.write(STAT.sub(lambda m: f"({m[1]} {totals[m[1]]})", first))
                checked += 1
            else:
                # Capture dates necessarily differ between disjoint runs;
                # hierarchy and every other non-statistic line must match.
                if not first.lstrip().startswith("(DATE ") and any(
                    line != first for line in lines
                ):
                    raise ValueError(f"header mismatch at {number}: {first!r}")
                out.write(first)
    result = {
        "status": "MAPPED_ICG_SAIF_MERGE_PASS",
        "output": str(output),
        "sha256": sha256(output.read_bytes()).hexdigest(),
        "duration_ps": str(sum(durations)),
        "checked_scalar_statistics": checked,
        "inputs": [
            {"path": str(path), "sha256": sha256(path.read_bytes()).hexdigest()}
            for path in inputs
        ],
    }
    output.with_suffix(".json").write_text(json.dumps(result, indent=2))
    return result


def main() -> None:
    parser = ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("inputs", type=Path, nargs="+")
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    result = merge(args.inputs, args.output)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
