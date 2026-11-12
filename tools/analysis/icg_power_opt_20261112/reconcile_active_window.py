"""Reuse unchanged models and sample only E203 doorbell through sequencer done."""
from common import *
from concurrent.futures import ThreadPoolExecutor
import importlib.util

AUDIT=ROOT/'power_reconciliation_20261112'


def main():
    AUDIT.mkdir(exist_ok=False)
    s=(ROOT/'power_main.cpp').read_text()
    s=s.replace('    bool power_tracing=false;','    bool power_tracing=false;\n    uint64_t power_zero=0;')
    s=s.replace('power_trace.open(path);power_tracing=true;',
                'power_zero=cycles;power_trace.open(path);power_tracing=true;power_trace.dump(uint64_t(0));')
    s=s.replace('(cycles-boot_base)*6667ULL','(cycles-power_zero)*6667ULL')
    assert s.count('        startPower();')==1
    s=s.replace('        startPower();','')
    s=s.replace('            doorbell_cycle = cycles;','            doorbell_cycle = cycles;\n            startPower();')
    s=s.replace('            done_cycle = cycles;','            done_cycle = cycles;\n            stopPower();')
    cpp=AUDIT/'active_window.cpp';cpp.write_text(s)
    inc=Path('/home/user005/tmp/vlenv/share/verilator/include')
    def variant(name):
        root=AUDIT/'active'/name;root.mkdir(parents=True)
        build=ROOT/name/'build';exe=root/'Vactive_encoder'
        cmd=[TOOL/'x86_64-conda-linux-gnu-c++','-std=c++14','-O2','-DVM_TRACE=1','-DVM_TRACE_SAIF=1',
             '-I'+str(build),'-I'+str(inc),'-I'+str(inc/'vltstd'),cpp,
             build/'Vencoder_e203_top__ALL.a',build/'verilated.o',build/'verilated_dpi.o',
             build/'verilated_saif_c.o',build/'verilated_threads.o','-pthread','-latomic','-o',exe]
        run(cmd,root/'link.log');records=[]
        for i in range(12):
            out=root/'layers'/f'layer{i:02d}';out.mkdir(parents=True)
            env=dict(firmware_env(),POWER_SAIF=str(out/'full.saif'))
            if name=='final':env['CPU_COPY_FIRMWARE']=str(ROOT/'combined/firmware_wfi.hex')
            run([exe,BASE/f'layer{i:02d}/image',BASE/f'layer{i:02d}/direct',out],out/'run.log',env=env)
            result=json.loads((out/'summary.json').read_text())
            assert result['status']=='E203_RTL_ENCODER_2X2_PASS' and result['doorbell_to_done_cycles']==58005
            for f in ['ln1_y_q88.hex','ln2_y_q88.hex','ln1_entry_data.hex','ln1_entry_scale.hex','ln2_entry_data.hex','ln2_entry_scale.hex']:
                assert sha(out/f)==sha(ROOT/name/'layers'/f'layer{i:02d}'/f)
            records.append(result);status('reconcile_'+name,'SAMPLING_ACTIVE',completed=i+1)
        # Use the same validated merge, with its only window check changed.
        ms=(ROOT/'merge_activity.py').read_text().replace("summary['boot_to_complete_cycles']","summary['doorbell_to_done_cycles']")
        ns=dict(__name__='window_merge');exec(compile(ms,'active_merge','exec'),ns)
        ns['ROOT']=AUDIT/'active';activity=ns['merge'](name)
        data=dict(status='ACTIVE_WINDOW_12LAYER_PASS',variant=name,layers=records,cycles=12*58005,
                  activity=str(activity),activity_sha256=sha(activity),model_archive_sha256=sha(build/'Vencoder_e203_top__ALL.a'))
        (root/'summary.json').write_text(json.dumps(data,indent=2));status('reconcile_'+name,'COMPLETED')
        return data
    with ThreadPoolExecutor(max_workers=2) as pool:results=list(pool.map(variant,['baseline','final']))
    (AUDIT/'active_sampling.json').write_text(json.dumps(results,indent=2));status('reconcile_sampling','COMPLETED')


if __name__=='__main__':
    try:main()
    except Exception as e:status('reconcile_sampling','FAILED',error=repr(e));raise
