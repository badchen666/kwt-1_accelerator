"""Normalize the accelerator subtree and sum twelve equal-hierarchy SAIFs."""
from common import *
import itertools,re

STAT=re.compile(r'\((T0|T1|TZ|TX|TB|TC) (\d+)\)')
DURATION=re.compile(r'\(DURATION (\d+)\)')


def normalize(path):
    s=path.read_text();duration=int(DURATION.search(s).group(1))
    summary=json.loads(path.with_name('summary.json').read_text())
    assert duration==summary['boot_to_complete_cycles']*6667,(path,duration,summary['boot_to_complete_cycles'])
    marker='(INSTANCE u_engine\n';begin=s.index(marker);depth=0;end=None
    for i in range(begin,len(s)):
        depth+=(s[i]=='(')-(s[i]==')')
        if not depth:end=i+1;break
    assert end
    body=s[begin:end].replace('(INSTANCE u_engine\n','(INSTANCE dma_parallel_top\n',1)
    body=re.sub(r'(?<!\\)\[',r'\\[',body);body=re.sub(r'(?<!\\)\]',r'\\]',body)
    out=path.with_name('engine.saif')
    out.write_text(f'''(SAIFILE
(SAIFVERSION "2.0")
(DIRECTION "backward")
(DESIGN )
(DATE "real E203 CPU-copy full-layer window")
(VENDOR "Verilator")
(PROGRAM_NAME "verilated_saif")
(VERSION "5.052")
(DIVIDER / )
(TIMESCALE 1 ps)
(DURATION {duration})
{body}
)
''')
    return out,duration


def merge(name):
    inputs=[];durations=[]
    for i in range(12):
        p,d=normalize(ROOT/name/'layers'/f'layer{i:02d}/full.saif');inputs.append(p);durations.append(d)
    output=ROOT/name/'activity_12layer.saif';files=[p.open() for p in inputs]
    checked=0
    try:
        with output.open('w') as out:
            for number,lines in enumerate(itertools.zip_longest(*files),1):
                assert all(l is not None for l in lines),(number,'line count mismatch')
                first=lines[0]
                if DURATION.search(first):
                    out.write(DURATION.sub(f'(DURATION {sum(durations)})',first));continue
                if STAT.search(first):
                    sig=STAT.sub('(<STAT>)',first)
                    assert all(STAT.sub('(<STAT>)',l)==sig for l in lines),(number,'different hierarchy')
                    totals={}
                    for l,d in zip(lines,durations):
                        values=dict((k,int(v)) for k,v in STAT.findall(l))
                        assert sum(values.get(k,0) for k in ('T0','T1','TZ','TX'))==d,(number,values,d)
                        for k,v in values.items():totals[k]=totals.get(k,0)+v
                    out.write(STAT.sub(lambda m:f'({m[1]} {totals[m[1]]})',first));checked+=1
                else:
                    assert all(l==first for l in lines),(number,first)
                    out.write(first)
    finally:
        for f in files:f.close()
    result=dict(status='E203_CPU_COPY_12LAYER_SAIF_MERGE_PASS',duration_ps=sum(durations),
                cycles=sum(durations)//6667,activity=str(output),sha256=sha(output),
                checked_scalar_statistics=checked,inputs=[dict(path=str(p),sha256=sha(p)) for p in inputs])
    (ROOT/name/'activity_manifest.json').write_text(json.dumps(result,indent=2))
    return output


if __name__=='__main__':
    import sys
    print(merge(sys.argv[1]))
