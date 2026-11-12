from common import *
from power_runner import TEMPLATE
from concurrent.futures import ThreadPoolExecutor
import re

AUDIT=ROOT/'power_reconciliation_20261112'


def case(name,synth,saif):
    out=AUDIT/'power'/name;out.mkdir(parents=True,exist_ok=False)
    t=TEMPLATE
    a=t.index('set_ideal_network [get_ports clk]');b=t.index('set a [read_saif',a)
    t=t[:a]+'''set_app_var high_fanout_net_threshold 0
remove_ideal_network -all
set_clock_transition 0.0 [all_clocks]
'''+t[b:]
    t=re.sub(r'^redirect.*timing_(?:max|min)\.rpt.*\n','',t,flags=re.M)
    for k,v in dict(OUT=out,DDC=synth/'netlist/dma_parallel_top.ddc',SDC=synth/'netlist/dma_parallel_top.sdc',SAIF=saif).items():t=t.replace('@'+k+'@',str(v))
    (out/'power.tcl').write_text(t);status('reconcile_power_'+name,'RUNNING')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'power.tcl'],out/'dc.log',cwd=out)
    log=(out/'dc.log').read_text(errors='replace');assert 'MATCHED_WORKLOAD_POWER_PASS' in log
    assert not re.findall(r'^Error:.*$',log,re.M)
    result=dict(name=name,netlist=str(synth),activity=str(saif),activity_sha256=sha(saif))
    for label in ['non_clock','groups']:
        s=(out/'reports'/f'power_{label}.rpt').read_text()
        m=re.search(r'^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW',s,re.M);assert m
        group={}
        for q in re.finditer(r'^\s*(memory|register|combinational|clock_network)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(',s,re.M):group[q[1]]=list(map(float,q.groups()[1:]))
        result[label]=dict(internal_mw=float(m[1]),switching_mw=float(m[2]),leakage_uw=float(m[3]),total_mw=float(m[4]),groups=group)
    (out/'summary.json').write_text(json.dumps(result,indent=2));status('reconcile_power_'+name,'COMPLETED')
    return result


try:
    old=OLD/'results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate/kwt1_12layer_dc.saif'
    # Reproduce the historical ~60 mW before comparing different windows.
    original=case('historical_compute',SYNTH,old)
    while not (AUDIT/'active_sampling.json').exists():
        p=ROOT/'reconcile_sampling.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('active sampling failed')
        status('reconcile_power','WAITING_FOR_ACTIVE_WINDOW');time.sleep(15)
    jobs=[('baseline_active',SYNTH,AUDIT/'active/baseline/activity_12layer.saif'),
          ('final_active',ROOT/'final/synthesis_timing_fixed',AUDIT/'active/final/activity_12layer.saif')]
    with ThreadPoolExecutor(max_workers=2) as pool:results=list(pool.map(lambda x:case(*x),jobs))
    (AUDIT/'power_comparison.json').write_text(json.dumps([original]+results,indent=2));status('reconcile_power','COMPLETED')
except Exception as e:status('reconcile_power','FAILED',error=repr(e));raise
