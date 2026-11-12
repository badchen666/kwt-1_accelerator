from pathlib import Path
import json, shutil
from common import ROOT,V1,V4,sha,status


def prepare_source(name):
    source=ROOT/name/'source'
    source.mkdir(parents=True,exist_ok=False)
    for folder in ('rtl','attention_top','third_party','filelists'):
        shutil.copytree(V1/'source'/folder,source/folder)
    (source/'sim').mkdir()
    shutil.copy2(V1/'source/sim/encoder_e203_cpu_copy_platform.sv',source/'sim/encoder_e203_cpu_copy_platform.sv')
    return source


def main():
    src=ROOT/'baseline/source'
    if not src.exists():src=prepare_source('baseline')
    s=(V4/'profile_main.cpp').read_text()
    s=s.replace('#include "Vencoder_e203_top.h"','#include "Vencoder_e203_top.h"\n#include "verilated_saif_c.h"')
    s=s.replace('    Vencoder_e203_top dut;','''    Vencoder_e203_top dut;
    VerilatedSaifC power_trace;
    bool power_tracing=false;
    void startPower() {
        if(const char* path=std::getenv("POWER_SAIF")) {
            power_trace.open(path);power_tracing=true;
        }
    }
    void stopPower() {
        if(power_tracing) {
            dut.clk=0;dut.eval();
            power_trace.dump(uint64_t((cycles-boot_base)*6667ULL));
            power_trace.close();power_tracing=false;
        }
    }''')
    s=s.replace('    Simulation() {','    Simulation() {\n        dut.trace(&power_trace,99);')
    s=s.replace('        dut.eval();\n        Verilated::timeInc(1);',
                '        dut.eval();\n        if(power_tracing)power_trace.dump(uint64_t((cycles-boot_base)*6667ULL+(dut.clk?3333ULL:0ULL)));\n        Verilated::timeInc(1);')
    assert s.count('if(power_tracing)power_trace.dump')==2
    s=s.replace('        boot_base = cycles;','        boot_base = cycles;\n        startPower();')
    s=s.replace('        sim.complete_cycle = sim.cycles;','        sim.complete_cycle = sim.cycles;\n        sim.stopPower();')
    s=s.replace('        Simulation sim;','        Verilated::traceEverOn(true);\n        Simulation sim;')
    for net in ('seq_wr_valid','seq_wr_ready'):
        s=s.replace('encoder_e203_top__DOT__'+net,
                    'encoder_e203_top__DOT__u_task_sequencer__DOT__'+net)
    (ROOT/'power_main.cpp').write_text(s)
    manifest=dict(commit='3148be4979ff8e32516f3f434147915e533b3f8d',
                  source=str(src),driver_base=str(V4/'profile_main.cpp'),
                  driver_sha256=sha(ROOT/'power_main.cpp'),period_ps=6667,
                  trace_window='CPU release through completion, identical boot_to_complete_cycles',
                  original_shared_sram_preload=False,trace_max_array=256)
    (ROOT/'manifest.json').write_text(json.dumps(manifest,indent=2))
    status('baseline','PREPARED')


if __name__=='__main__':main()
