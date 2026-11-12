from common import *
import re

STATS=re.compile(r'^\s*\((gclk|clk_out) \(T0 (\d+)\) \(T1 (\d+)\) \(TZ (\d+)\) \(TX (\d+)\) \(TB (\d+)\) \(TC (\d+)\)\)')
INSTANCE=re.compile(r'^\s*\(INSTANCE ([^\s)]+)')


def clock_stats(path):
    scopes=[];depth=0;result={};duration=None
    with Path(path).open() as f:
        for line in f:
            m=re.search(r'\(DURATION (\d+)\)',line)
            if m:duration=int(m[1])
            i=INSTANCE.search(line)
            if i:scopes.append((i[1],depth+1))
            m=STATS.search(line)
            if m:
                values=dict(zip(('T0','T1','TZ','TX','TB','TC'),map(int,m.groups()[1:])))
                assert sum(values[k] for k in ('T0','T1','TX','TZ'))==duration
                result['/'.join(n for n,d in scopes)+'/'+m[1]]=values
            depth+=line.count('(')-line.count(')')
            while scopes and depth<scopes[-1][1]:scopes.pop()
    assert depth==0
    return duration,result


def main():
    data={}
    for name in ('baseline','optimized','combined'):
        while not (ROOT/name/'regression.json').exists():
            status('activity_audit','WAITING',variant=name);time.sleep(15)
        clocks={};duration=0
        for i in range(12):
            d,stats=clock_stats(ROOT/name/'layers'/f'layer{i:02d}/full.saif');duration+=d
            for net,values in stats.items():
                if net not in clocks:clocks[net]={k:0 for k in values}
                for k,v in values.items():clocks[net][k]+=v
        cycles=duration//6667
        for net,v in clocks.items():
            assert v['TX']==v['TZ']==0
            v.update(active_cycles=v['TC']/2,enabled_fraction=v['TC']/(2*cycles))
        data[name]=dict(duration_ps=duration,cycles=cycles,clocks=clocks)
        (ROOT/'activity_clock_audit.json').write_text(json.dumps(dict(status='IN_PROGRESS',variants=data),indent=2))
    result=dict(status='THREE_VARIANT_CLOCK_ACTIVITY_AUDIT_PASS',variants=data,
                metric='Measured RTL gclk/clk_out transitions divided by twice the full-window cycle count',
                cpu_mw_credited=False)
    (ROOT/'activity_clock_audit.json').write_text(json.dumps(result,indent=2));status('activity_audit','COMPLETED')


if __name__=='__main__':main()
