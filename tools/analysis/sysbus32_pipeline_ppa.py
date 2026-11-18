#!/usr/bin/env python3
"""Fail-closed SMIC40 synthesis/power flow for the SysBus32 pipeline worktree."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import re
import subprocess

STD_DB = "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
SMALL_SP = "/home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
SMALL_TP = "/home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
TCM_DB = "/home/user005/work/encoder_icg_power_opt_20261112_v1/contest_ppa_20261112/lib/RAMSP4096X16.db"
SHARED_DB = "/home/user005/work/encoder_icg_power_opt_20261112_v1/contest_ppa_20261112/lib/RAMTP1024X16.db"
SLOT = "/home/user005/work/mxfp8_mxe/parameterized_kn/scripts/eda/with_eda_slot.sh"
KINDS = ("engine", "e203", "control", "shared_sram")
TASKS = 12
LAYERS_PER_TASK = 12
ACTIVITY_WINDOWS = TASKS * LAYERS_PER_TASK
SINGLE_TASK_CYCLES = 3_993_924
CLOCK_MHZ = 150.0


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def dump(path, value):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def header(source, out):
    libs = [os.environ.get("SMIC40_STD_DB", STD_DB), os.environ.get("RAMSP128_DB", SMALL_SP),
            os.environ.get("RAMTP128_DB", SMALL_TP), os.environ.get("RAMSP4096_DB", TCM_DB),
            os.environ.get("RAMTP1024_DB", SHARED_DB)]
    for lib in libs:
        if not Path(lib).is_file():
            raise FileNotFoundError(f"Missing characterized library: {lib}")
    (out / "WORK").mkdir(parents=True, exist_ok=True)
    (out / "reports").mkdir(exist_ok=True)
    return f'''set OUT {out}
set_host_options -max_cores 16
set target_library [list {' '.join(libs)}]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set_app_var hdlin_enable_presto true
set hdlin_unresolved_modules black_box
define_design_lib WORK -path "$OUT/WORK"
'''


def constraints():
    return '''create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
set_dont_touch_network [get_ports clk]
set active_inputs [remove_from_collection [all_inputs] [get_ports {clk rst_n cpu_rst_n}]]
set_input_delay 0.100 -clock clk $active_inputs
set_drive 0.050 $active_inputs
set clock_output_ports [get_ports -quiet {inspect_core_clk core_csr_clk}]
if {[sizeof_collection $clock_output_ports] > 0} {remove_output_delay $clock_output_ports}
if {[sizeof_collection $clock_output_ports] > 0} {
    set data_output_ports [remove_from_collection [all_outputs] $clock_output_ports]
    set_dont_touch_network $clock_output_ports
} else {
    set data_output_ports [all_outputs]
}
set_output_delay 0.100 -clock clk $data_output_ports
set_load 0.010 [all_outputs]
set reset_ports [get_ports -quiet {rst_n cpu_rst_n}]
if {[sizeof_collection $reset_ports] > 0} {set_false_path -from $reset_ports}
'''


def filelist(source, e203=False):
    paths = []
    for raw in (source / "filelists/encoder_e203_cpu_copy.f").read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("-F"):
            nested = source / "filelists" / line[2:].strip()
            lines = nested.read_text().splitlines()
        else:
            lines = [line]
        for item in lines:
            item = item.strip()
            if not item or item.startswith(("#", "-F")) or "sirv_sim_ram.v" in item or "sirv_gnrl_ram.v" in item:
                continue
            path = (source / "filelists" / item).resolve()
            is_e203 = "third_party/hbirdv2" in path.as_posix() or path.name == "e203_subsys_nice_core.sv"
            if e203 != is_e203:
                continue
            if not e203 and path.name in ("shared_sram_512kbyte.v", "encoder_task_sequencer.sv",
                                          "encoder_e203_cpu_copy_platform.sv"):
                continue
            paths.append(path)
    if not paths or not all(path.is_file() for path in paths):
        raise RuntimeError("Invalid source filelist")
    return paths


def finish(top):
    return f'''current_design {top}
redirect -file "$OUT/reports/area.rpt" {{report_area -hierarchy -nosplit}}
redirect -file "$OUT/reports/qor.rpt" {{report_qor -nosplit}}
redirect -file "$OUT/reports/timing_max.rpt" {{report_timing -delay_type max -max_paths 10 -nosplit}}
redirect -file "$OUT/reports/timing_min.rpt" {{report_timing -delay_type min -max_paths 10 -nosplit}}
redirect -file "$OUT/reports/constraints.rpt" {{report_constraint -all_violators -nosplit}}
redirect -file "$OUT/reports/check_design.rpt" {{check_design}}
write -format ddc -hierarchy -output "$OUT/{top}.ddc"
write -format verilog -hierarchy -output "$OUT/{top}_mapped.v"
puts "SYSBUS32_SYNTHESIS_PASS {top}"
exit
'''


def synth(source, out, kind):
    work = out / ("synth_" + kind)
    text = header(source, work)
    macro = source / "syn/dc/contest_ppa/contest_sram_macros.sv"
    if kind == "engine":
        # Keep the reused 512 KiB shared SRAM as one zero-area black box.
        # Internal AB/WB and Softmax buffers still bind to real characterized macros.
        sources = filelist(source)
        top = "dma_parallel_top"
    elif kind == "e203":
        sources = [macro] + filelist(source, e203=True)
        top = "e203_cpu_top"
    elif kind == "shared_sram":
        sources = [macro]
        top = "shared_sram_512kbyte"
    else:
        sources = [source / "rtl/sequencer/encoder_task_sequencer.sv",
                   source / "sim/encoder_e203_cpu_copy_platform.sv"]
        top = "encoder_e203_top"
        text += f"read_ddc {out / 'synth_engine/dma_parallel_top.ddc'}\n"
        text += f"read_ddc {out / 'synth_e203/e203_cpu_top.ddc'}\n"
    defines = ("SYNTHESIS USE_ACC ENCODER_N6 ENCODER_FULL ENCODER_GELU_RTL "
               "MXFP8_USE_SMIC40_SRAM SOFTMAX_USE_SMIC40_SRAM")
    text += "analyze -format sverilog -define {" + defines + "} [list " + " ".join(map(str, sources)) + "]\n"
    text += f"elaborate {top}\ncurrent_design {top}\nlink\nuniquify\n" + constraints()
    if kind == "engine":
        text += '''set shared_cells [get_cells -quiet u_r2/u_shared_sram_sysbus/u_shared_sram]
if {[sizeof_collection $shared_cells] != 1} {puts "FATAL_SHARED_SRAM_BLACK_BOX_COUNT";exit 5}
set_dont_touch $shared_cells true
set tp_write_pins [get_pins -hierarchical -quiet * -filter "full_name =~ *CLKB"]
if {[sizeof_collection $tp_write_pins] != 8} {puts "FATAL_RAMTP128_CLKB_COUNT";exit 7}
create_generated_clock -name softmax_sram_write -source [get_ports clk] -divide_by 1 -invert $tp_write_pins
create_generated_clock -name mxe_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_mxe_clk_gate/gclk]
create_generated_clock -name softmax_compute_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_softmax/u_softmax_compute_clk_gate/gclk]
create_generated_clock -name ln_core_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_n6_ln/u_ln_core_clk_gate/gclk]
create_generated_clock -name shared_quant_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_n6_ln/u_shared_quant_clk_gate/gclk]
create_generated_clock -name ffn1_gelu_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_ffn1_clk_gate/gclk]
set added_clock_count 0
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "full_name =~ *clk_gate/gclk"] {
    set pin_name [get_object_name $pin]
    if {[lsearch -exact {u_mxe_clk_gate/gclk u_softmax/u_softmax_compute_clk_gate/gclk u_n6_ln/u_ln_core_clk_gate/gclk u_n6_ln/u_shared_quant_clk_gate/gclk u_ffn1_clk_gate/gclk} $pin_name] >= 0} {continue}
    incr added_clock_count
    create_generated_clock -name fine_gated_$added_clock_count -source [get_ports clk] -divide_by 1 $pin
}
set_clock_gating_style -sequential_cell latch -positive_edge_logic {and} -control_point none -minimum_bitwidth 8 -max_fanout 64
'''
    if kind == "control":
        text += "set_dont_touch [get_cells {u_engine u_e203_cpu_top}]\n"
    if kind == "engine":
        # Model the input capacitance of the excluded shared-SRAM partition on
        # its black-box boundary nets.  Reapply the same rules after the first
        # compile: optimization can otherwise discard the external loads and
        # hierarchical port design-rule constraints before incremental repair.
        cap_model = source / "syn/dc/contest_ppa/shared_sram_interface_caps.tcl"
        if not cap_model.is_file():
            raise FileNotFoundError(f"Missing mapped shared-SRAM interface model: {cap_model}")
        engine_rules = f'''source {cap_model}
set shared_inst u_r2/u_shared_sram_sysbus/u_shared_sram
set shared_cap_port_count 0
foreach port_name [array names shared_input_cap] {{
    set shared_pin [get_pins -quiet "$shared_inst/$port_name"]
    if {{[sizeof_collection $shared_pin] != 1}} {{puts "FATAL_SHARED_CAP_PIN=$port_name";exit 9}}
    set shared_net [get_nets -quiet -of_objects $shared_pin]
    if {{[sizeof_collection $shared_net] != 1}} {{puts "FATAL_SHARED_CAP_NET=$port_name";exit 9}}
    set_load $shared_input_cap($port_name) $shared_net
    incr shared_cap_port_count
}}
if {{$shared_cap_port_count != 352}} {{puts "FATAL_SHARED_CAP_PORT_COUNT=$shared_cap_port_count";exit 9}}
set block_designs [get_designs -quiet mxfp8_block_dot_core*]
if {{[sizeof_collection $block_designs] != 4}} {{puts "FATAL_MXE_BLOCK_DESIGN_COUNT";exit 9}}
foreach_in_collection block_design $block_designs {{
    current_design $block_design
    set block_valid [get_ports -quiet valid_in]
    if {{[sizeof_collection $block_valid] != 1}} {{puts "FATAL_MXE_VALID_PORT_COUNT";exit 9}}
    set_max_fanout 32 $block_valid
    set_max_transition 1.0 $block_valid
}}
# Limit only the reciprocal reset input.  A single CLKBUFV4 driving
# all 392 asynchronous reset loads otherwise leaves a final
# max_transition violation even after a generic incremental compile.
set recip_design [get_designs -quiet softmax_reciprocal_u53_x4]
if {{[sizeof_collection $recip_design] != 1}} {{puts "FATAL_RECIP_DESIGN_COUNT";exit 9}}
current_design $recip_design
set recip_reset [get_ports -quiet rst_n]
if {{[sizeof_collection $recip_reset] != 1}} {{puts "FATAL_RECIP_RESET_PORT_COUNT";exit 9}}
set_max_fanout 32 $recip_reset
set_max_transition 1.0 $recip_reset
current_design dma_parallel_top
'''
        text += engine_rules
        text += "compile_ultra -gate_clock -no_autoungroup\n"
        text += "set_max_area 1038089.280126\n"
        text += engine_rules
        # Size/buffer high-fanout nets to satisfy library transition limits.
        text += "set_cost_priority -design_rules\n"
        text += "compile_ultra -incremental -no_autoungroup\n"
        # Preserve the characterized black-box boundary in the reported and
        # written final design; incremental optimization may drop set_load.
        text += engine_rules
    elif kind == "e203":
        # The unmodified open-source core needs cross-hierarchy optimization
        # for its IFU/EXU/ITCM control cone; do not forbid auto-ungrouping.
        text += "set_cost_priority -delay\n"
        text += "compile_ultra -timing_high_effort_script\n"
        # Repair the external-input-to-TCM min paths without editing the core.
        text += "set_fix_hold [get_clocks clk]\n"
        text += "set_cost_priority -design_rules\n"
        text += "compile -incremental_mapping -map_effort high\n"
    elif kind == "control":
        # Prioritize delay after narrowing descriptor arithmetic and moving N6
        # target-count addition out of the runtime completion cone in RTL.
        text += "set_cost_priority -delay\n"
        text += "compile_ultra -timing_high_effort_script\n"
    elif kind == "shared_sram":
        # Pre-CTS uses one ideal clock for both macro ports; hold uncertainty
        # would otherwise create artificial CLKA-to-CLKB zero-delay paths.
        # Keep setup uncertainty and repair real input/data hold paths.
        text += "set_clock_uncertainty -hold 0.0 [get_clocks clk]\n"
        text += "compile_ultra -no_autoungroup\n"
        text += "set_fix_hold [get_clocks clk]\n"
        text += "set_cost_priority -design_rules\n"
        text += "compile -incremental_mapping -map_effort high\n"
    else:
        text += "compile_ultra -no_autoungroup\n"
    if kind == "control":
        text += "remove_cell [get_cells {u_engine u_e203_cpu_top}]\n"
    if kind == "engine":
        text += '''set ramsp_count [sizeof_collection [get_cells -hierarchical * -filter "ref_name == RAMSP128X16"]]
set ramtp_count [sizeof_collection [get_cells -hierarchical * -filter "ref_name == RAMTP128X16"]]
if {$ramsp_count != 132 || $ramtp_count != 8} {puts "FATAL_INTERNAL_SRAM_MAPPING RAMSP=$ramsp_count RAMTP=$ramtp_count";exit 8}
set shared_count [sizeof_collection [get_cells -quiet u_r2/u_shared_sram_sysbus/u_shared_sram]]
if {$shared_count != 1} {puts "FATAL_SHARED_SRAM_INSTANCE_COUNT=$shared_count";exit 8}
set shared_macro_count [sizeof_collection [get_cells -hierarchical * -filter "ref_name == RAMTP1024X16"]]
if {$shared_macro_count != 0} {puts "FATAL_SHARED_SRAM_MUST_BE_BLACK_BOX=$shared_macro_count";exit 8}
redirect -file "$OUT/reports/memory_accounting.rpt" {puts "RAMSP128X16=$ramsp_count RAMTP128X16=$ramtp_count SHARED_SRAM_BLACK_BOX=$shared_count SHARED_RAMTP1024X16=$shared_macro_count"}
'''
    if kind == "shared_sram":
        text += "set n [sizeof_collection [get_cells -hierarchical * -filter \"ref_name == RAMTP1024X16\"]]\nif {$n != 256} {puts \"FATAL_SHARED_MACRO_COUNT=$n\";exit 8}\n"
    if kind == "e203":
        text += "set n [sizeof_collection [get_cells -hierarchical * -filter \"ref_name == RAMSP4096X16\"]]\nif {$n != 16} {puts \"FATAL_TCM_MACRO_COUNT=$n\";exit 8}\n"
    text += finish(top)
    (work / "synth.tcl").write_text(text)
    run_dc(work, work / "synth.tcl", "SYSBUS32_SYNTHESIS_PASS")


def run_dc(work, script, marker):
    command = ["dc_shell", "-no_home_init", "-no_local_init", "-f", str(script)]
    if Path(SLOT).is_file():
        command = ["bash", SLOT, "--"] + command
    with (work / "dc.log").open("w") as log:
        subprocess.run(command, cwd=work, stdout=log, stderr=subprocess.STDOUT, check=True)
    text = (work / "dc.log").read_text(errors="replace")
    if marker not in text or re.findall(r"^Error:.*$", text, re.M):
        raise RuntimeError(f"DC failed or reported errors: {work / 'dc.log'}")


def power(source, out, activity, kind):
    work = out / ("power_" + kind)
    text = header(source, work)
    top = dict(engine="dma_parallel_top", e203="e203_cpu_top", control="encoder_e203_top",
               shared_sram="shared_sram_512kbyte")[kind]
    ddc = out / ("synth_" + kind) / (top + ".ddc")
    prefix = f"activity_{ACTIVITY_WINDOWS}window"
    manifest_path = activity / f"{prefix}_manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(manifest_path)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    expected_cycles = TASKS * SINGLE_TASK_CYCLES
    if (manifest.get("status") != "SYSBUS32_SAIF_MERGE_PASS"
            or manifest.get("windows") != ACTIVITY_WINDOWS
            or manifest.get("cycles") != expected_cycles
            or manifest.get("duration_ps") != expected_cycles * 6667):
        raise RuntimeError("The 144-window activity manifest does not match the contest timing")
    saif = activity / f"{prefix}_{kind}.saif"
    if not ddc.is_file() or not saif.is_file():
        raise FileNotFoundError((ddc, saif))
    partition = manifest.get("partitions", {}).get(kind, {})
    if partition.get("sha256") != sha(saif):
        raise RuntimeError(f"SAIF digest mismatch for {kind}")
    text += f'''saif_map -start
read_ddc {ddc}
current_design {top}
link
create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
# Price the mapped clock-pin and clock-gating loads instead of discarding them
# as ideal high-fanout nets. This remains pre-CTS: no physical tree or RC yet.
set_app_var high_fanout_net_threshold 0
remove_ideal_network -all
set_clock_transition 0.050 [all_clocks]
set a [read_saif -input {saif} -instance_name {top} -auto_map_names -verbose]
if {{!$a}} {{puts stderr "FATAL_NO_SAIF";exit 12}}
redirect -file "$OUT/reports/saif_annotation.rpt" {{report_saif -hierarchy}}
redirect -file "$OUT/reports/power_groups.rpt" {{report_power -groups {{memory register combinational sequential io_pad black_box clock_network}} -nosplit}}
redirect -file "$OUT/reports/power_hier.rpt" {{report_power -hierarchy -nosplit}}
redirect -file "$OUT/reports/area.rpt" {{report_area -hierarchy -nosplit}}
puts "SYSBUS32_POWER_PASS {kind}"
exit
'''
    (work / "power.tcl").write_text(text)
    run_dc(work, work / "power.tcl", "SYSBUS32_POWER_PASS")


def parse_power(out, kind):
    base = out / ("power_" + kind) / "reports"
    text = (base / "power_groups.rpt").read_text()
    match = re.search(r"^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW", text, re.M)
    if not match:
        raise RuntimeError(f"No total power for {kind}")
    area_text = (base / "area.rpt").read_text()
    area = re.search(r"Total cell area:\s+(\d+\.\d+)", area_text)
    if not area:
        raise RuntimeError(f"No area for {kind}")
    annotation_text = (base / "saif_annotation.rpt").read_text()
    annotation = {}
    for name in ("Nets", "Ports", "Pins"):
        found = re.search(rf"^\s*{name}\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)\((\d+\.\d+)%\)"
                          rf"\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)", annotation_text, re.M)
        if not found:
            raise RuntimeError(f"No {name} annotation for {kind}")
        annotation[name] = dict(user=int(found[1]), user_percent=float(found[2]),
                                default=int(found[3]), default_percent=float(found[4]),
                                propagated=int(found[5]), propagated_percent=float(found[6]), total=int(found[7]))
    groups = {}
    for item in re.finditer(r"^\s*(memory|register|combinational|clock_network|black_box|io_pad|sequential)\s+"
                            r"(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(", text, re.M):
        values = dict(internal_mw=float(item[2]), switching_mw=float(item[3]),
                      leakage_uw=float(item[4]), total_mw=float(item[5]))
        if min(values.values()) < 0:
            raise RuntimeError(f"Non-physical negative power group for {kind}: {item[1]}")
        groups[item[1]] = values
    if "clock_network" not in groups:
        raise RuntimeError(f"Missing clock-network power for {kind}")
    return dict(internal_mw=float(match[1]), switching_mw=float(match[2]),
                total_mw=float(match[4]), dynamic_mw=float(match[1]) + float(match[2]),
                leakage_uw=float(match[3]), area_um2=float(area[1]), groups=groups,
                annotation=annotation, power_groups_sha256=sha(base / "power_groups.rpt"),
                saif_annotation_sha256=sha(base / "saif_annotation.rpt"))


def report(out):
    powers = {kind: parse_power(out, kind) for kind in KINDS}
    area = (powers["engine"]["area_um2"] + powers["control"]["area_um2"]) / 1e6
    total_cycles = TASKS * SINGLE_TASK_CYCLES
    total_seconds = total_cycles / (CLOCK_MHZ * 1e6)
    scenarios = {}
    for name, included in (("with_shared_sram", KINDS), ("without_shared_sram", KINDS[:-1])):
        total = sum(powers[kind]["total_mw"] for kind in included)
        single_energy = total * SINGLE_TASK_CYCLES / (CLOCK_MHZ * 1000.0)
        scenarios[name] = dict(components=list(included), total_mw=total,
                               internal_mw=sum(powers[kind]["internal_mw"] for kind in included),
                               switching_mw=sum(powers[kind]["switching_mw"] for kind in included),
                               dynamic_mw=sum(powers[kind]["dynamic_mw"] for kind in included),
                               leakage_uw=sum(powers[kind]["leakage_uw"] for kind in included),
                               # mW × ms = µJ; one task takes 26.626160 ms at 150 MHz.
                               single_task_energy_uj=single_energy,
                               total_12task_energy_uj=single_energy * TASKS)
    result = dict(status="SYSBUS32_CONTEST_12TASK_PRE_CTS_PPA_MEASURED",
                  stage="pre-CTS DC", clock_mhz=CLOCK_MHZ,
                  process="SMIC40 HVT TT 1.10 V 25 C", period_ns=6.667,
                  tasks=TASKS, layers_per_task=LAYERS_PER_TASK,
                  valid_windows=ACTIVITY_WINDOWS, activity_windows=ACTIVITY_WINDOWS,
                  total_cycles=total_cycles, single_task_cycles=SINGLE_TASK_CYCLES,
                  total_seconds_150mhz=total_seconds,
                  single_task_ms_150mhz=SINGLE_TASK_CYCLES / (CLOCK_MHZ * 1000.0),
                  throughput_task_s=TASKS / total_seconds,
                  area_mm2=area, area_limit_mm2=2.25, area_margin_mm2=2.25-area,
                  area_accounting="Engine without shared SRAM macro array, plus new control and 32-bit SysBus bridge; E203, TCM and shared SRAM excluded.",
                  power_accounting="Selected ctrl[29] data path with 144-window SAIF plus DC default/propagated activity. Unannotated/default nodes are reported, not assumed zero-power.",
                  clock_power_accounting="Mapped clock-pin and clock-gating loads included with high_fanout_net_threshold=0 and 50 ps clock transition; physical CTS buffers and extracted clock-wire RC excluded.",
                  workload="Repeat the same validated twelve-layer representative workload twelve times; not twelve distinct audio samples.",
                  powers=powers, scenarios=scenarios,
                  timing_signoff="Not post-CTS/post-layout; inspect synth_*/reports/timing_{max,min}.rpt and constraints.rpt.",
                  accuracy_status="Official frozen test-set accuracy not measured.")
    if area > 2.25:
        result["status"] = "SYSBUS32_PIPELINE_AREA_LIMIT_FAIL"
    dump(out / "final_ppa.json", result)
    print(json.dumps(result, ensure_ascii=False, indent=2))


def main():
    global SINGLE_TASK_CYCLES
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["synth", "power", "report"] + ["synth_" + x for x in KINDS] + ["power_" + x for x in KINDS])
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--activity", type=Path)
    parser.add_argument("--single-task-cycles", type=int, default=SINGLE_TASK_CYCLES,
                        help="Measured twelve-layer task cycles; must match the 144-window SAIF manifest")
    args = parser.parse_args()
    if args.single_task_cycles <= 0:
        parser.error("--single-task-cycles must be positive")
    SINGLE_TASK_CYCLES = args.single_task_cycles
    source, out = args.source.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if args.action.startswith("synth"):
        kinds = KINDS if args.action == "synth" else [args.action[6:]]
        for kind in kinds:
            synth(source, out, kind)
    elif args.action.startswith("power"):
        if not args.activity:
            parser.error("power requires --activity containing activity_144window_*.saif and its manifest")
        kinds = KINDS if args.action == "power" else [args.action[6:]]
        for kind in kinds:
            power(source, out, args.activity.resolve(), kind)
    else:
        report(out)


if __name__ == "__main__":
    main()
