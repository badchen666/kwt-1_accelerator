from common import *
from activity_audit import clock_stats

try:
    while not (ROOT/'final/regression.json').exists():time.sleep(10)
    p=ROOT/'activity_clock_audit.json'
    while not p.exists() or json.loads(p.read_text())['status']!='THREE_VARIANT_CLOCK_ACTIVITY_AUDIT_PASS':time.sleep(10)
    data=json.loads(p.read_text());clocks={};duration=0
    for i in range(12):
        d,stats=clock_stats(ROOT/'final/layers'/f'layer{i:02d}/full.saif');duration+=d
        for net,v in stats.items():
            if net not in clocks:clocks[net]={k:0 for k in v}
            for k,x in v.items():clocks[net][k]+=x
    cycles=duration//6667
    for net,v in clocks.items():
        assert v['TX']==v['TZ']==0
        v.update(active_cycles=v['TC']/2,enabled_fraction=v['TC']/(2*cycles))
    assert sum('/u_engine/' in n and n.endswith('/gclk') for n in clocks)==56
    data['variants']['final']=dict(duration_ps=duration,cycles=cycles,clocks=clocks)
    data['status']='FOUR_VARIANT_CLOCK_ACTIVITY_AUDIT_PASS'
    p.write_text(json.dumps(data,indent=2));status('final_activity','COMPLETED')
except Exception as e:
    status('final_activity','FAILED',error=repr(e));raise
