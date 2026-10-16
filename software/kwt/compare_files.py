"""Compare ordered validation predictions or named checkpoint NPZ packages."""
import argparse
import numpy as np
from .common import save_json
from .compare import compare,accuracy_delta,first_divergence

def main():
    p=argparse.ArgumentParser()
    p.add_argument('reference');p.add_argument('candidate');p.add_argument('--mode',choices=['float','bits'],default='float')
    p.add_argument('--atol',type=float,default=2e-4);p.add_argument('--rtol',type=float,default=2e-4)
    p.add_argument('--output',required=True);a=p.parse_args()
    with np.load(a.reference,allow_pickle=False) as rz,np.load(a.candidate,allow_pickle=False) as cz:
        r={k:rz[k] for k in rz.files};c={k:cz[k] for k in cz.files}
    if set(r)!=set(c):raise ValueError('checkpoint names differ')
    report={}
    if 'sample_id' in r:
        if not np.array_equal(r['sample_id'],c['sample_id']) or not np.array_equal(r['label'],c['label']):
            raise ValueError('ordered sample IDs and labels must agree')
        report['accuracy']=accuracy_delta(r['label'],r['logits'],c['logits'])
    rr={k:v for k,v in r.items() if v.dtype.kind in 'fiu'}
    cc={k:c[k] for k in rr}
    report['tensors']={k:dict(**compare(v,cc[k],mode=a.mode,atol=a.atol,rtol=a.rtol),reference_min=float(v.min()),reference_max=float(v.max())) for k,v in rr.items()}
    report['first_divergence']=first_divergence(rr,cc,mode=a.mode,atol=a.atol,rtol=a.rtol)
    report['passed']=all(v['passed'] for v in report['tensors'].values())
    report['candidate_event_policy']='Saturation/overflow counters must be supplied by candidate backend; not inferred from decoded values'
    save_json(a.output,report)
    raise SystemExit(0 if report['passed'] else 1)

if __name__=='__main__':main()
