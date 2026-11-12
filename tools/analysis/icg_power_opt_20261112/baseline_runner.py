from common import *
import prepare_baseline

try:
    status('baseline','PREPARING')
    prepare_baseline.main()
    status('baseline','BUILDING_SAIF_MODEL')
    log=ROOT/'baseline/build.log'
    if log.exists():log.rename(log.with_name('build_attempt_'+str(time.time_ns())+'.log'))
    sim=build('baseline')
    status('baseline','SAMPLING_12_LAYERS')
    summary=regression('baseline',sim)
    assert summary['total_cycles']==2134704,summary['total_cycles']
    status('baseline','SAIF_SAMPLING_PASS',total_cycles=summary['total_cycles'])
except Exception as e:
    status('baseline','FAILED',error=repr(e));raise
