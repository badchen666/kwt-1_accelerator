from common import *
import prepare_optimized

try:
    status('optimized','PREPARING')
    prepare_optimized.main()
    status('optimized','BUILDING_SAIF_MODEL')
    sim=build('optimized')
    status('optimized','SAMPLING_12_LAYERS')
    summary=regression('optimized',sim)
    assert summary['total_cycles']==2134704,summary['total_cycles']
    status('optimized','SAIF_SAMPLING_PASS',total_cycles=summary['total_cycles'])
except Exception as e:
    status('optimized','FAILED',error=repr(e));raise
