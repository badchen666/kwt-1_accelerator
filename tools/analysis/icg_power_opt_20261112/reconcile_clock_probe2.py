from common import *
import ast,re

try:
    tree=ast.parse((ROOT/'reconcile_clock_probe.py').read_text())
    t=next(ast.literal_eval(n.value) for n in tree.body if isinstance(n,ast.Assign) and any(isinstance(x,ast.Name) and x.id=='TCL' for x in n.targets))
    out=ROOT/'power_reconciliation_20261112/clock_probe_effective';out.mkdir(parents=True,exist_ok=False)
    t=t.replace('foreach attr {toggle_rate static_probability activity_source related_clock}',
                'foreach attr {switching_activity static_probability saif_toggle_rate_flag related_clock}')
    t=t.replace('proc probe_pin {f pin} {','proc probe_pin {f pin} {\n    global OUT')
    t=t.replace('        puts $f "NET [get_object_name $net]"','''        puts $f "NET [get_object_name $net]"
        redirect -append -file "$OUT/reports/net_power_calculation.rpt" {report_power_calculation $net -nosplit}''')
    for k,v in dict(OUT=out,DDC=ROOT/'final/synthesis_timing_fixed/netlist/dma_parallel_top.ddc',SDC=ROOT/'final/synthesis_timing_fixed/netlist/dma_parallel_top.sdc',SAIF=ROOT/'final/activity_12layer.saif').items():t=t.replace('@'+k+'@',str(v))
    (out/'probe.tcl').write_text(t);status('clock_probe_effective','RUNNING')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'probe.tcl'],out/'dc.log',cwd=out)
    assert 'CLOCK_ACTIVITY_PROBE_FINISHED' in (out/'dc.log').read_text(errors='replace')
    status('clock_probe_effective','COMPLETED')
except Exception as e:status('clock_probe_effective','FAILED',error=repr(e));raise
