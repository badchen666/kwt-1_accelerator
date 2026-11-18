#!/usr/bin/env python3
"""Summarize the real E203 shared-SRAM preload by address region."""
from pathlib import Path
import argparse


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("preload", type=Path)
    args = parser.parse_args()
    records = []
    for line in args.preload.read_text().splitlines():
        fields = line.split()
        if fields:
            records.append((int(fields[0], 16), int(fields[1], 16)))
    groups = []
    for index, (addr, strb) in enumerate(records):
        kind = "descriptor" if 0x1000 <= addr < 0x5280 else "data"
        if not groups or groups[-1]["kind"] != kind or addr > groups[-1]["next"] + 256:
            groups.append(dict(kind=kind, start=addr, end=addr, next=addr, count=0, first=index))
        group = groups[-1]
        group["count"] += 1
        group["end"] = addr
        group["next"] = addr + (64 if strb == 1 else 32)
    print(f"records={len(records)}")
    for group in groups:
        print(f"{group['kind']:10s} 0x{group['start']:05x}..0x{group['end']:05x} "
              f"records={group['count']:4d} first_record={group['first']}")


if __name__ == "__main__":
    main()
