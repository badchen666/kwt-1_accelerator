#!/usr/bin/env python3
"""Estimate ideal 32-bit SysBus preload time from the exported SRAM images."""
from pathlib import Path
import json

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "sim/results/kwt1_12layer"
CATEGORIES = [
    ("descriptors", 0x01000, 0x08000),
    ("zero", 0x08000, 0x09000),
    ("X_mxfp8", 0x09000, 0x10000),
    ("Wq_mxfp8", 0x10000, 0x14000),
    ("Wk_mxfp8", 0x14000, 0x18000),
    ("Wv_mxfp8", 0x18000, 0x1C000),
    ("Wc_mxfp8", 0x1C000, 0x20000),
    ("W2_mxfp8", 0x51000, 0x61000),
    ("LN1_X_q88", 0x61000, 0x64200),
    ("W1_mxfp8", 0x6C000, 0x7C000),
    ("FFN1_bias_q88", 0x7C000, 0x7C200),
    ("LN1_params_q88", 0x7D000, 0x7D200),
    ("LN2_params_q88", 0x7D400, 0x7D600),
]

def category(address):
    for name, start, end in CATEGORIES:
        if start <= address < end:
            return name
    raise ValueError(f"unclassified preload address: 0x{address:08x}")

def parse_layer(layer):
    path = RESULTS / f"layer{layer:02d}/image/e203_sram_preload.hex"
    records = []
    for line_number, line in enumerate(path.read_text(encoding="ascii").splitlines(), 1):
        fields = line.split()
        if len(fields) != 10:
            raise ValueError(f"{path}:{line_number}: expected 10 fields")
        address, strobe = (int(value, 16) for value in fields[:2])
        records.append((address, strobe))
    categories = {}
    for address, strobe in records:
        name = category(address)
        item = categories.setdefault(name, {"records": 0, "bytes": 0, "sysbus_write_beats": 0})
        item["records"] += 1
        item["bytes"] += strobe.bit_count()
        # All partial records in the checked image are one-byte scale/zero writes.
        # Full records need eight 32-bit beats; each sparse byte needs its own write.
        item["sysbus_write_beats"] += 8 if strobe == 0xFFFFFFFF else strobe.bit_count()
    full_records = sum(strobe == 0xFFFFFFFF for _, strobe in records)
    partial = sorted({strobe for _, strobe in records if strobe != 0xFFFFFFFF})
    valid_bytes = sum(strobe.bit_count() for _, strobe in records)
    sysbus_beats = sum(8 if strobe == 0xFFFFFFFF else strobe.bit_count() for _, strobe in records)
    summary = json.loads((RESULTS / f"layer{layer:02d}/e203/summary.json").read_text(encoding="utf-8"))
    if summary["preload_records"] != len(records):
        raise ValueError(f"layer {layer}: summary/image record mismatch")
    return {
        "layer": layer,
        "records": len(records),
        "full_records": full_records,
        "partial_records": len(records) - full_records,
        "partial_strobes": [f"0x{strobe:08x}" for strobe in partial],
        "valid_bytes": valid_bytes,
        "packed_bandwidth_floor_cycles": (valid_bytes + 3) // 4,
        "layout_aware_sysbus_write_cycles": sysbus_beats,
        "doorbell_to_done_cycles": summary["doorbell_to_done_cycles"],
        "categories": categories,
    }

layers = [parse_layer(layer) for layer in range(12)]
first = layers[0]
for item in layers[1:]:
    for key in ("records", "full_records", "partial_records", "partial_strobes",
                "valid_bytes", "packed_bandwidth_floor_cycles",
                "layout_aware_sysbus_write_cycles", "doorbell_to_done_cycles", "categories"):
        if item[key] != first[key]:
            raise ValueError(f"layer {item['layer']} differs from layer 0 in {key}")

single_engine = first["doorbell_to_done_cycles"]
single_transfer = first["layout_aware_sysbus_write_cycles"]
twelve_engine = sum(item["doorbell_to_done_cycles"] for item in layers)
twelve_transfer = sum(item["layout_aware_sysbus_write_cycles"] for item in layers)
result = {
    "clock_mhz": 150,
    "layer0": first,
    "single_layer": {
        "engine_cycles": single_engine,
        "transfer_cycles": single_transfer,
        "total_cycles": single_engine + single_transfer,
        "transfer_us": single_transfer / 150,
        "total_us": (single_engine + single_transfer) / 150,
        "packed_floor_total_cycles": single_engine + first["packed_bandwidth_floor_cycles"],
        "packed_floor_total_us": (single_engine + first["packed_bandwidth_floor_cycles"]) / 150,
    },
    "twelve_layers": {
        "engine_cycles": twelve_engine,
        "transfer_cycles": twelve_transfer,
        "total_cycles": twelve_engine + twelve_transfer,
        "transfer_ms": twelve_transfer / 150000,
        "total_ms": (twelve_engine + twelve_transfer) / 150000,
        "packed_floor_total_cycles": twelve_engine + sum(item["packed_bandwidth_floor_cycles"] for item in layers),
        "packed_floor_total_ms": (twelve_engine + sum(item["packed_bandwidth_floor_cycles"] for item in layers)) / 150000,
    },
}
def audit_dtcm_stream(layer):
    """Expand the emitted stream and compare it with every original SRAM record."""
    preload_path = RESULTS / f"layer{layer:02d}/image/e203_sram_preload.hex"
    original = []
    for line in preload_path.read_text(encoding="ascii").splitlines():
        fields = line.split()
        original.append((int(fields[0], 16), int(fields[1], 16),
                         tuple(int(value, 16) for value in fields[2:])))
    stream_path = ROOT / f"sim/results/kwt1_12layer_dtcm_strided16/layer{layer:02d}/e203/e203_dtcm_stream.hex"
    words = [int(line, 16) for line in stream_path.read_text(encoding="ascii").splitlines()]
    decoded = []
    counts = {"burst16_records": 0, "strided16_records": 0, "single_full_records": 0,
              "scale16_records": 0, "scale_records": 0}
    cursor = 0
    while cursor < len(words):
        header = words[cursor]
        cursor += 1
        if header & 0xFFF00018 != 0xA0000000:
            raise ValueError(f"layer {layer}: malformed DTCM stream header 0x{header:08x}")
        address = (header & 0xFFFFFFE0) - 0xA0000000
        record_type = header & 7
        if record_type == 0:
            decoded.append((address, 0xFFFFFFFF, tuple(words[cursor:cursor + 8])))
            cursor += 8
            counts["single_full_records"] += 1
        elif record_type == 1:
            decoded.append((address, 1, (words[cursor] & 0xFF,) + (0,) * 7))
            cursor += 1
            counts["scale_records"] += 1
        elif record_type in (2, 4):
            destination_stride = 32 if record_type == 2 else 128
            for block in range(16):
                start = cursor + block * 8
                decoded.append((address + block * destination_stride, 0xFFFFFFFF,
                                tuple(words[start:start + 8])))
            cursor += 128
            counts["burst16_records" if record_type == 2 else "strided16_records"] += 1
        elif record_type == 3:
            for scale in range(16):
                packed_word = words[cursor + scale // 4]
                value = (packed_word >> ((scale % 4) * 8)) & 0xFF
                decoded.append((address + scale * 128, 1, (value,) + (0,) * 7))
            cursor += 4
            counts["scale16_records"] += 1
        else:
            raise ValueError(f"layer {layer}: reserved DTCM stream type")
        if cursor > len(words):
            raise ValueError(f"layer {layer}: truncated DTCM stream record")
    # Full records and scales are written in separate sections, so compare the
    # complete record multisets rather than their emission order.
    if sorted(decoded) != sorted(original):
        raise ValueError(f"layer {layer}: packed stream differs from original preload records")
    return {
        **counts,
        "stream_records": sum(counts.values()),
        "expanded_preload_records": len(decoded),
        "stream_bytes": len(words) * 4,
    }


measured_path = ROOT / "sim/results/kwt1_12layer_dtcm_strided16/summary.json"
if measured_path.exists():
    measured = json.loads(measured_path.read_text(encoding="utf-8"))
    totals = measured["totals_cycles"]
    if totals["e203_doorbell_to_done_cycles"] != twelve_engine:
        raise ValueError("measured engine cycles differ from the original preload baseline")
    if measured["status"] != "KWT1_12LAYER_RTL_PASS" or len(measured["layers"]) != 12:
        raise ValueError("measured twelve-layer regression did not pass completely")
    original = json.loads((ROOT / "sim/results/kwt1_12layer/summary.json").read_text(encoding="utf-8"))
    if [item["input_sha256"] for item in measured["layers"]] != [item["input_sha256"] for item in original["layers"]]:
        raise ValueError("DTCM regression changed the RTL-chained layer inputs")
    stream_audits = []
    for layer, item in enumerate(measured["layers"]):
        expected = {
            "e203_boot_to_doorbell_cycles": 143274,
            "e203_copy_first_to_last_cycles": 143247,
            "e203_doorbell_to_done_cycles": 58005,
            "e203_boot_to_complete_cycles": 201292,
            "e203_cpu_sram_writes": 23409,
            "dtcm_stream_bytes": 89736,
            "direct_numeric_status": "PASS",
            "e203_status": "E203_RTL_ENCODER_2X2_PASS",
        }
        for key, value in expected.items():
            if item[key] != value:
                raise ValueError(f"layer {layer}: unexpected {key}={item[key]}")
        e203 = json.loads((ROOT / f"sim/results/kwt1_12layer_dtcm_strided16/layer{layer:02d}/e203/summary.json").read_text(encoding="utf-8"))
        for key in ("ln1_y_mismatches", "ln1_entry_data_mismatches", "ln1_entry_scale_mismatches",
                    "ln2_y_mismatches", "ln2_entry_data_mismatches", "ln2_entry_scale_mismatches"):
            if e203[key] != 0:
                raise ValueError(f"layer {layer}: nonzero {key}")
        stream_audit = audit_dtcm_stream(layer)
        if stream_audit["stream_bytes"] != item["dtcm_stream_bytes"]:
            raise ValueError(f"layer {layer}: DTCM stream size mismatch")
        stream_audits.append(stream_audit)
    for layer, stream_audit in enumerate(stream_audits[1:], 1):
        if stream_audit != stream_audits[0]:
            raise ValueError(f"layer {layer}: DTCM stream structure differs from layer 0")
    expected_structure = {
        "burst16_records": 59,
        "strided16_records": 108,
        "single_full_records": 37,
        "scale16_records": 108,
        "scale_records": 9,
        "stream_records": 321,
        "expanded_preload_records": 4446,
        "stream_bytes": 89736,
    }
    if stream_audits[0] != expected_structure:
        raise ValueError("unexpected strided-data stream structure")
    firmware_words = len((ROOT / "sim/firmware/e203_firmware.hex").read_text(encoding="ascii").splitlines())
    if firmware_words != 596:
        raise ValueError(f"unexpected strided-data firmware size: {firmware_words}")
    result["dtcm_stream_audit"] = {
        "status": "PASS",
        "layers_verified": 12,
        **stream_audits[0],
    }
    result["rtl_measured"] = {
        "status": measured["status"],
        "source": str(measured_path.relative_to(ROOT)),
        "firmware_instructions": firmware_words,
        "single_layer": {
            "boot_to_doorbell_cycles": measured["layers"][0]["e203_boot_to_doorbell_cycles"],
            "copy_first_to_last_cycles": measured["layers"][0]["e203_copy_first_to_last_cycles"],
            "boot_to_complete_cycles": measured["layers"][0]["e203_boot_to_complete_cycles"],
            "boot_to_complete_us": measured["layers"][0]["e203_boot_to_complete_cycles"] / 150,
        },
        "twelve_layers": {
            "boot_to_doorbell_cycles": totals["e203_boot_to_doorbell_cycles"],
            "copy_first_to_last_cycles": totals["e203_copy_first_to_last_cycles"],
            "boot_to_complete_cycles": totals["e203_boot_to_complete_cycles"],
            "boot_to_complete_ms": totals["e203_boot_to_complete_cycles"] / 150000,
        },
        "total_cpu_sram_writes": measured["total_cpu_sram_writes"],
        "total_dtcm_stream_bytes": measured["total_dtcm_stream_bytes"],
    }
    previous_path = ROOT / "sim/results/kwt1_12layer_dtcm_scale16/summary.json"
    previous = json.loads(previous_path.read_text(encoding="utf-8"))
    previous_totals = previous["totals_cycles"]
    single_copy_saved = previous["layers"][0]["e203_boot_to_doorbell_cycles"] - measured["layers"][0]["e203_boot_to_doorbell_cycles"]
    single_total_saved = previous["layers"][0]["e203_boot_to_complete_cycles"] - measured["layers"][0]["e203_boot_to_complete_cycles"]
    twelve_total_saved = previous_totals["e203_boot_to_complete_cycles"] - totals["e203_boot_to_complete_cycles"]
    result["strided16_improvement"] = {
        "baseline_source": str(previous_path.relative_to(ROOT)),
        "single_copy_cycles_saved": single_copy_saved,
        "single_copy_reduction_percent": single_copy_saved * 100.0 / previous["layers"][0]["e203_boot_to_doorbell_cycles"],
        "single_total_cycles_saved": single_total_saved,
        "single_total_reduction_percent": single_total_saved * 100.0 / previous["layers"][0]["e203_boot_to_complete_cycles"],
        "twelve_total_cycles_saved": twelve_total_saved,
        "twelve_total_reduction_percent": twelve_total_saved * 100.0 / previous_totals["e203_boot_to_complete_cycles"],
    }
print(json.dumps(result, ensure_ascii=False, indent=2))
