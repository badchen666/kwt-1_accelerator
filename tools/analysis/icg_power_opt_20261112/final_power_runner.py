from common import *
from merge_activity import merge
from power_runner import TEMPLATE
import re

try:
    while not (ROOT/'final/regression.json').exists() or not (ROOT/'final/mapping_audit.json').exists():
        for name in ('final','final_mapping'):
            p=ROOT/(name+'.status.json')
            if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError(name+' failed')
        status('final_power','WAITING_FOR_MAPPING_AND_ACTIVITY');time.sleep(20)
    saif=merge('final');out=ROOT/'final/power';out.mkdir(exist_ok=False)
    t=TEMPLATE
    for k,v in dict(OUT=out,DDC=ROOT/'final/synthesis/netlist/dma_parallel_top.ddc',SDC=ROOT/'final/synthesis/netlist/dma_parallel_top.sdc',SAIF=saif).items():t=t.replace('@'+k+'@',str(v))
    (out/'power.tcl').write_text(t);status('final_power','RUNNING_DC')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'power.tcl'],out/'dc.log',cwd=out)
    s=(out/'dc.log').read_text(errors='replace');assert 'MATCHED_WORKLOAD_POWER_PASS' in s
    assert not re.findall(r'^Error:.*$',s,re.M),re.findall(r'^Error:.*$',s,re.M)
    status('final_power','COMPLETED')
except Exception as e:
    status('final_power','FAILED',error=repr(e));raise
