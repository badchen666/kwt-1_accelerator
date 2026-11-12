#!/usr/bin/env python3
"""Generate a VCS replay that records SAIF only for mapped automatic ICGs."""
from argparse import ArgumentParser
from pathlib import Path


def verilog_hierarchy(path: str) -> str:
    parts = path.split("/")
    # DC preserves flattened generate-block labels such as
    # "g_mxe[0].u_array_fp32" as one escaped identifier.  Escape the whole
    # slash-delimited component, not merely its final register suffix.
    parts = [
        "\\" + part + " " if any(c in part for c in "[].") else part
        for part in parts
    ]
    return "tb.dut." + ".".join(parts)


def main() -> None:
    parser = ArgumentParser()
    parser.add_argument("base", type=Path)
    parser.add_argument("gates", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--macros", type=Path)
    args = parser.parse_args()

    text = args.base.read_text()
    gates = [line.strip() for line in args.gates.read_text().splitlines() if line.strip()]
    macro_count = 0
    if args.macros:
        rows = [line.split("\t") for line in args.macros.read_text().splitlines() if line.strip()]
        assert all(len(row) == 2 and row[0].startswith("RAM") for row in rows)
        macro_count = len(rows)
        # This VCS release rejects library macro instances as SAIF regions.
        # Their parent banks are valid regions and include exactly the macro
        # pins plus the small amount of bank-local logic.
        gates += [row[1].rsplit("/", 1)[0] for row in rows]
    gates = list(dict.fromkeys(gates))
    assert gates
    old_region = "$set_toggle_region(tb.dut);"
    assert text.count(old_region) == 1
    # VCS O-2018 accepts several regions in one call; repeated one-region
    # calls are ignored after the first region on this installed release.
    regions = "$set_toggle_region(\n" + ",\n".join(
        verilog_hierarchy(gate) for gate in gates
    ) + ");"
    text = text.replace(old_region, regions)
    old_monitor = '$set_gate_level_monitoring("off");'
    assert text.count(old_monitor) == 1
    text = text.replace(old_monitor, '$set_gate_level_monitoring("on");')
    for variable, filename in {
        "copy_path": "copy.saif",
        "compute_path": "compute.saif",
        "response_path": "full.saif",
        "pilot_path": "pilot.saif",
    }.items():
        old = f"$toggle_report({variable},1.0e-12,tb.dut)"
        assert text.count(old) == 1, old
        text = text.replace(old, f'$toggle_report("{filename}",1.0e-12,tb.dut)')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(text)
    print(
        f"generated={args.output} region_count={len(gates)} "
        f"macro_count={macro_count}"
    )


if __name__ == "__main__":
    main()
