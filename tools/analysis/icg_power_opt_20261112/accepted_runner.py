"""Price only 150 MHz timing-closed mapped candidates; retain rejected runs."""
from common import *
from power_runner import main as power
from merge_activity import merge

try:
    while not (ROOT/'timing_fix.status.json').exists() or json.loads((ROOT/'timing_fix.status.json').read_text())['stage']!='COMPLETED':
        p=ROOT/'timing_fix.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('timing repair failed')
        status('accepted','WAITING_FOR_TIMING_REPAIR');time.sleep(15)
    env=dict(ENV,BASE_SYNTHESIS='timing_fix',MAPPING_STATUS='final_mapping_fixed',
             MAPPING_OUT='final/synthesis_timing_fixed',MAPPING_AUDIT='mapping_audit_timing_fixed.json',
             REUSE_IDLE_BUNDLE=str(ROOT/'final/synthesis/netlist/idle_bundle_mapped.v'))
    status('accepted','MAPPING_FINAL_IDLE_GATES')
    run(['python3',ROOT/'final_mapping_runner.py'],ROOT/'final_mapping_fixed.launcher.log',env=env)
    # The final activity is invariant to the synthesis-only repair.
    if not (ROOT/'final/activity_manifest.json').exists():merge('final')
    for name,synth in [('optimized',ROOT/'timing_fix'),('combined',ROOT/'timing_fix'),('final',ROOT/'final/synthesis_timing_fixed')]:
        status('accepted','MEASURING',variant=name)
        power(name,synth_override=synth,out_name='power_timing_fixed',status_name=name+'_fixed_power')
    status('accepted','COMPLETED')
except Exception as e:
    status('accepted','FAILED',error=repr(e));raise
