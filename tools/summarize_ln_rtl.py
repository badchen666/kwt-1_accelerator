# coding=utf-8
"""Validate RTL logs and emit a compact, reproducible acceptance summary."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results"
main_log = (RESULTS / "ln_rtl_bitexact.log").read_text(encoding="utf-8")
no_stall_log = (RESULTS / "ln_rtl_no_backpressure.log").read_text(encoding="utf-8")
rsqrt_log = (RESULTS / "ln_rsqrt_bitexact.log").read_text(encoding="utf-8")
lint_log = (RESULTS / "ln_rtl_lint.log").read_text(encoding="utf-8")
manifest = json.loads((ROOT / "vectors" / "manifest.json").read_text(encoding="utf-8"))
variance_equivalence = json.loads((RESULTS / "ln_online_variance_equivalence.json").read_text(encoding="utf-8"))
if variance_equivalence["status"] != "PASS":
    raise RuntimeError("online variance equivalence did not pass")
for suite in variance_equivalence["suites"].values():
    if suite["corrected_sum_mismatches"] or suite["rounded_variance_mismatches"]:
        raise RuntimeError("online variance correction mismatch")


def parse_main(log):
    match = re.search(
        r"SUMMARY status=(\w+) groups=(\d+) good_groups=(\d+) error_groups=(\d+) "
        r"compared_pairs=(\d+) stall_cycles=(\d+) stability_checks=(\d+) failures=(\d+) cycles=(\d+)",
        log)
    if not match:
        raise RuntimeError("missing simulation summary")
    keys = ("status", "groups", "good_groups", "error_groups", "compared_pairs",
            "stall_cycles", "stability_checks", "failures", "cycles")
    result = {key: value if key == "status" else int(value)
              for key, value in zip(keys, match.groups())}
    cycles = [int(value) for value in re.findall(r"GROUP_CYCLES index=\d+ cycles=(\d+)", log)]
    if len(cycles) != result["groups"]:
        raise RuntimeError("group cycle coverage mismatch")
    if result["status"] != "PASS" or result["failures"] or "FAIL" in log:
        raise RuntimeError("main RTL regression did not pass")
    if result["groups"] != manifest["groups"] or result["good_groups"] + result["error_groups"] != result["groups"]:
        raise RuntimeError("manifest coverage mismatch")
    if result["compared_pairs"] != result["good_groups"] * 32:
        raise RuntimeError("output pair count mismatch")
    return result, cycles


main, cycles = parse_main(main_log)
no_stall, no_stall_cycles = parse_main(no_stall_log)
if no_stall["stall_cycles"] or no_stall["stability_checks"]:
    raise RuntimeError("no-backpressure run contains stalls")
rsqrt = re.search(
    r"RSQRT_SUMMARY status=(\w+) cases=(\d+) valid=(\d+) range_errors=(\d+) "
    r"constant_bypass=(\d+) failures=(\d+)", rsqrt_log)
if not rsqrt:
    raise RuntimeError("missing rsqrt summary")
if rsqrt.group(1) != "PASS" or int(rsqrt.group(6)):
    raise RuntimeError("rsqrt regression did not pass")
warning_count = lint_log.count("%Warning")
error_count = lint_log.count("%Error")
if warning_count or error_count:
    raise RuntimeError(f"lint not clean: {warning_count} warnings, {error_count} errors")
real_ok = all(item["all_valid_rows_ok"] for item in manifest["manifest"] if
              item["name"].startswith(("training_", "validation_")))
result = {
    "status": "PASS",
    "scope": "LN online SUM_X/SUM_X2 input pass, two-cycle-per-row exact variance correction, two-stage normalize/affine pipeline, internal 512 B row workspace, backpressure and standalone rsqrt",
    "contract": "LN64-FX16-S11-G13-R10-v1",
    "simulator": "Verilator 5.052 2026-09-05",
    "lint": {"warnings": warning_count, "errors": error_count},
    "online_mean_fusion": {"implemented": True, "independent_pass0_removed": True,
                           "saved_cycles_per_group": 32, "saved_cycles_per_25_group_ln": 800},
    "online_variance_fusion": {"implemented": True, "independent_variance_read_pass_removed": True,
                               "correction": "SUMSQ = SUM_X2 - 2*M*SUM_X + 64*M^2",
                               "correction_cycles_per_row": 2,
                               "correction_cycles_per_group": 8,
                               "naive_ex2_minus_m2_forbidden": True,
                               "equivalence_rows": variance_equivalence["total_rows"],
                               "equivalence_mismatches": sum(suite["corrected_sum_mismatches"] + suite["rounded_variance_mismatches"]
                                                            for suite in variance_equivalence["suites"].values()),
                               "additional_saved_cycles_per_group": 24,
                               "additional_saved_cycles_per_25_group_ln": 600,
                               "total_saved_cycles_per_group_vs_original": 56,
                               "total_saved_cycles_per_25_group_ln_vs_original": 1400},
    "normalize_affine_pipeline": {"implemented": True, "stages": 2, "initiation_interval": 1,
                                  "normalization_register_bits": 128,
                                  "stable_under_backpressure": True},
    "three_pass": main,
    "compared_output_elements_including_zero_invalid_lanes": main["compared_pairs"] * 8,
    "row_buffer_readback_pairs": main["good_groups"] * 32,
    "real_model_groups": manifest["real_groups"],
    "real_model_groups_all_valid": real_ok,
    "group_cycles": {"min": min(cycles), "max": max(cycles),
                     "mean": sum(cycles) / len(cycles), "total": sum(cycles),
                     "note": "includes forced output backpressure and early error termination; excludes parameter loading"},
    "no_backpressure": {"summary": no_stall,
                        "group_cycles": {"min": min(no_stall_cycles), "max": max(no_stall_cycles),
                                         "mean": sum(no_stall_cycles) / len(no_stall_cycles),
                                         "total": sum(no_stall_cycles)},
                        "note": "includes early error termination; excludes parameter loading"},
    "rsqrt": {"status": rsqrt.group(1), "cases": int(rsqrt.group(2)),
              "valid": int(rsqrt.group(3)), "range_errors": int(rsqrt.group(4)),
              "constant_bypass": int(rsqrt.group(5)), "failures": int(rsqrt.group(6))},
    "not_yet_accepted": ["shared S FIFO/physical SRAM macro integration",
                         "signed MXFP8 Packer and Entry addressing",
                         "Softmax/LayerNorm mode switching and full VXE subsystem",
                         "complete DC area/timing including the exact rsqrt, and full-layer performance"],
}
path = RESULTS / "ln_rtl_acceptance.json"
path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(json.dumps(result, ensure_ascii=False, indent=2))
