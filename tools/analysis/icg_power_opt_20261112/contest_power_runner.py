#!/usr/bin/env python3
"""Synthesize and price the contest system partitions from matched SAIF activity."""
from common import *
import argparse
import re

OUT = Path(os.environ.get("CONTEST_PPA_OUT", str(ROOT / "contest_ppa_20261112")))
LIB_ROOT = ROOT / "contest_ppa_20261112"
SRC = ROOT / "final/source"
MACRO_RTL = ROOT / "contest_sram_macros.sv"
STD_DB = "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
SMALL_SP = "/home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
SMALL_TP = "/home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
LIBS = [STD_DB, SMALL_SP, SMALL_TP, str(LIB_ROOT / "lib/RAMSP4096X16.db"), str(LIB_ROOT / "lib/RAMTP1024X16.db")]

PREAMBLE = """set_host_options -max_cores 4
set target_library [list @LIBS@]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set_app_var hdlin_enable_presto true
set hdlin_unresolved_modules black_box
define_design_lib WORK -path "$OUT/WORK"
"""


def tcl_header(out):
    out.mkdir(parents=True, exist_ok=True)
    (out / "WORK").mkdir(exist_ok=True)
    return f"set OUT {out}\n" + PREAMBLE.replace("@LIBS@", " ".join(LIBS))


def constraints(top):
    return f"""create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
set_dont_touch_network [get_ports clk]
set active_inputs [remove_from_collection [all_inputs] [get_ports {{clk rst_n cpu_rst_n}}]]
set_input_delay 0.100 -clock clk $active_inputs
set_drive 0.050 $active_inputs
set_output_delay 0.100 -clock clk [all_outputs]
set_load 0.010 [all_outputs]
set reset_ports [get_ports -quiet {{rst_n cpu_rst_n}}]
if {{[sizeof_collection $reset_ports] > 0}} {{set_false_path -from $reset_ports}}
"""


def finish(top):
    return f"""current_design {top}
redirect -file "$OUT/reports/area.rpt" {{report_area -hierarchy -nosplit}}
redirect -file "$OUT/reports/references.rpt" {{report_reference -hierarchy -nosplit}}
redirect -file "$OUT/reports/check_design.rpt" {{check_design}}
redirect -file "$OUT/reports/qor.rpt" {{report_qor -nosplit}}
write -format ddc -hierarchy -output "$OUT/{top}.ddc"
write -format verilog -hierarchy -output "$OUT/{top}_mapped.v"
puts "CONTEST_SYNTHESIS_PASS {top}"
exit
"""


def e203_sources():
    result = []
    for raw in (SRC / "filelists/encoder_e203_cpu_copy.f").read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith("-F"):
            continue
        if "sirv_gnrl_ram.v" in line or "sirv_sim_ram.v" in line:
            continue
        path = (SRC / "filelists" / line).resolve()
        if "third_party/hbirdv2" in path.as_posix() or path.name == "e203_subsys_nice_core.sv":
            result.append(path)
    return result


def synth(kind):
    out = OUT / ("synth_" + kind)
    (out / "reports").mkdir(parents=True, exist_ok=True)
    text = tcl_header(out)
    if kind == "e203":
        sources = [MACRO_RTL] + e203_sources()
        top = "e203_cpu_top"
    elif kind == "shared_sram":
        sources = [MACRO_RTL]
        top = "shared_sram_512kbyte"
    elif kind == "control":
        sources = [SRC / "rtl/sequencer/encoder_task_sequencer.sv",
                   SRC / "sim/encoder_e203_cpu_copy_platform.sv"]
        top = "encoder_e203_top"
        text += f"read_ddc {LIB_ROOT / 'synth_e203/e203_cpu_top.ddc'}\n"
        text += f"read_ddc {ROOT / 'final/synthesis_timing_fixed/netlist/dma_parallel_top.ddc'}\n"
    else:
        raise ValueError(kind)
    text += "analyze -format sverilog -define {SYNTHESIS USE_ACC ENCODER_N6 ENCODER_FULL ENCODER_GELU_RTL} [list " + " ".join(map(str, sources)) + "]\n"
    text += f"elaborate {top}\ncurrent_design {top}\nlink\nuniquify\n"
    if kind == "control":
        text += "set_dont_touch [get_cells {u_engine u_e203_cpu_top}]\n"
    text += constraints(top)
    text += "compile_ultra -no_autoungroup\n"
    if kind == "control":
        # Preserve interface loading during optimization, then remove the two
        # reused blocks so this DDC prices only new glue and the sequencer.
        text += "current_design encoder_e203_top\nremove_cell [get_cells {u_engine u_e203_cpu_top}]\n"
    if kind == "shared_sram":
        text += "set n [sizeof_collection [get_cells -hierarchical * -filter \"ref_name == RAMTP1024X16\"]]\nif {$n != 256} {puts \"FATAL_SHARED_MACRO_COUNT=$n\";exit 8}\n"
    if kind == "e203":
        text += "set n [sizeof_collection [get_cells -hierarchical * -filter \"ref_name == RAMSP4096X16\"]]\nif {$n != 16} {puts \"FATAL_TCM_MACRO_COUNT=$n\";exit 8}\n"
    text += finish(top)
    (out / "synth.tcl").write_text(text)
    status("contest_synth_" + kind, "RUNNING")
    run([SLOT, "--", "dc_shell", "-no_home_init", "-no_local_init", "-f", out / "synth.tcl"], out / "dc.log", cwd=out)
    log = (out / "dc.log").read_text(errors="replace")
    assert "CONTEST_SYNTHESIS_PASS" in log
    errors = re.findall(r"^Error:.*$", log, re.M)
    assert not errors, errors
    status("contest_synth_" + kind, "COMPLETED")


def power(kind):
    out = OUT / ("power_" + kind)
    (out / "reports").mkdir(parents=True, exist_ok=True)
    if kind == "engine":
        ddc = ROOT / "final/synthesis_timing_fixed/netlist/dma_parallel_top.ddc"
        top = "dma_parallel_top"
    else:
        top = {"e203": "e203_cpu_top", "shared_sram": "shared_sram_512kbyte", "control": "encoder_e203_top"}[kind]
        ddc = LIB_ROOT / ("synth_" + kind) / (top + ".ddc")
    saif = OUT / f"activity_12task_{kind}.saif"
    mapped_saif = OUT / "activity_12task_engine_mapped.saif"
    assert ddc.is_file() and saif.is_file(), (ddc, saif)
    activity_read = f"set a [read_saif -input {saif} -instance_name {top} -auto_map_names -verbose]\nif {{!$a}} {{puts stderr \"FATAL_NO_SAIF\";exit 12}}"
    if kind == "engine" and OUT.resolve() == LIB_ROOT.resolve() and mapped_saif.is_file():
        activity_read += f"\nset b [read_saif -input {mapped_saif} -instance_name {top} -auto_map_names -verbose]\nif {{!$b}} {{puts stderr \"FATAL_NO_MAPPED_SAIF\";exit 13}}"
    clock_setup = (f"read_sdc {ROOT / 'final/synthesis_timing_fixed/netlist/dma_parallel_top.sdc'}"
                   if kind == "engine" else "create_clock -name clk -period 6.667 [get_ports clk]")
    root_clock_setup = ("""set_app_var high_fanout_net_threshold 0
remove_ideal_network -all
set_clock_transition 0.0 [all_clocks]""" if kind == "engine" else "set_ideal_network [get_ports clk]")
    ideal_option = "" if kind == "engine" else "-no_propagate"
    gate_pin_filter = "*clk_gate/gclk" if kind == "engine" else "*clk_gate/gclk || full_name =~ *clkgate/clk_out || full_name =~ *clkgate/*/Z"
    text = tcl_header(out)
    text += f"""saif_map -start
read_ddc {ddc}
current_design {top}
link
{clock_setup}
set_clock_uncertainty 0.050 [get_clocks clk]
{root_clock_setup}
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "{gate_pin_filter}"] {{
    set net [get_nets -of_objects $pin]
    if {{[sizeof_collection $net]}} {{set_ideal_network {ideal_option} $net}}
}}
foreach clock_net {{mxe_clk ffn1_clk u_n6_ln/ln_core_clk u_n6_ln/shared_quant_clk u_softmax/softmax_compute_clk u_e203_cpu/u_e203_clk_ctrl/u_exu_clkgate/clk_out}} {{
    set net [get_nets -quiet $clock_net]
    if {{[sizeof_collection $net]}} {{set_ideal_network {ideal_option} $net}}
}}
foreach_in_collection cell [get_cells -hierarchical -quiet * -filter "ref_name =~ CLKLA*"] {{
    set pin [get_pins -quiet [get_object_name $cell]/Q]
    if {{[sizeof_collection $pin]}} {{set_ideal_network {ideal_option} [get_nets -of_objects $pin]}}
}}
{activity_read}
redirect -file "$OUT/reports/saif_annotation.rpt" {{report_saif -hierarchy}}
redirect -file "$OUT/reports/power_groups.rpt" {{report_power -groups {{memory register combinational sequential io_pad black_box clock_network}} -nosplit}}
redirect -file "$OUT/reports/power_hier.rpt" {{report_power -hierarchy -nosplit}}
redirect -file "$OUT/reports/area.rpt" {{report_area -hierarchy -nosplit}}
puts "CONTEST_POWER_PASS {kind}"
exit
"""
    (out / "power.tcl").write_text(text)
    status("contest_power_" + kind, "RUNNING")
    run([SLOT, "--", "dc_shell", "-no_home_init", "-no_local_init", "-f", out / "power.tcl"], out / "dc.log", cwd=out)
    log = (out / "dc.log").read_text(errors="replace")
    assert "CONTEST_POWER_PASS" in log
    errors = re.findall(r"^Error:.*$", log, re.M)
    assert not errors, errors
    status("contest_power_" + kind, "COMPLETED")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["synth_e203", "synth_shared_sram", "synth_control", "power_e203", "power_shared_sram", "power_control", "power_engine"])
    args = parser.parse_args()
    try:
        if args.action.startswith("synth_"):
            synth(args.action[6:])
        else:
            power(args.action[6:])
    except Exception as exc:
        status("contest_" + args.action, "FAILED", error=repr(exc))
        raise


if __name__ == "__main__":
    main()
