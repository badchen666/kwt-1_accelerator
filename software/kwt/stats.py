"""Exact streaming moments and histograms; bounded deterministic quantile sample."""
import numpy as np

class Observer:
    def __init__(self):
        self.data={}
        self.edges=np.r_[-np.inf,-np.logspace(6,-8,113),0,np.logspace(-8,6,113),np.inf]

    def add(self,name,values):
        a=np.asarray(values)
        f=a[np.isfinite(a)].astype(np.float64)
        if name not in self.data:
            self.data[name]=dict(n=0,nan=0,inf=0,min=float('inf'),max=-float('inf'),total=0.,sumsq=0.,hist=np.zeros(len(self.edges)-1,np.int64),samples=[])
        d=self.data[name]
        d['nan']+=int(np.isnan(a).sum()); d['inf']+=int(np.isinf(a).sum())
        if not len(f): return
        d['n']+=len(f); d['min']=min(d['min'],float(f.min())); d['max']=max(d['max'],float(f.max()))
        d['total']+=float(f.sum()); d['sumsq']+=float(f@f)
        indices=np.searchsorted(self.edges,f,side='right')-1
        d['hist']+=np.bincount(indices,minlength=len(self.edges)-1)
        # Equal contribution per sample; fixed deterministic evenly spaced positions.
        per=a.reshape(a.shape[0],-1)
        ix=np.linspace(0,per.shape[1]-1,min(64,per.shape[1]),dtype=int)
        sample=np.abs(per[:,ix]).ravel()
        d['samples'].append(sample[np.isfinite(sample)])

    def report(self):
        result={}
        for name,d in self.data.items():
            q=np.concatenate(d['samples'])
            mean=d['total']/d['n']
            result[name]=dict(count=d['n'],min=d['min'],max=d['max'],absmax=max(abs(d['min']),abs(d['max'])),mean=mean,std=float(np.sqrt(max(0,d['sumsq']/d['n']-mean**2))),nan_count=d['nan'],inf_count=d['inf'],absolute_quantiles=dict(zip(['p50','p90','p99','p999'],map(float,np.quantile(q,[.5,.9,.99,.999])))),quantile_sample_count=len(q),histogram_counts=d['hist'].tolist())
        return dict(quantile_method='deterministic 64 positions per sample, approximate; exact moments and histogram over all elements',histogram_edges=[float(x) if np.isfinite(x) else ('-inf' if x<0 else '+inf') for x in self.edges],tensors=result)

def stability(previous,current):
    changes={}
    for n,c in current['tensors'].items():
        a=previous['tensors'][n]
        before=a['absolute_quantiles']['p99']; after=c['absolute_quantiles']['p99']
        changes[n]=dict(p99_relative_change=abs(after-before)/max(abs(before),1e-6),absmax_relative_change=abs(c['absmax']-a['absmax'])/max(a['absmax'],1e-6))
    vals=[v['p99_relative_change'] for v in changes.values()]
    return dict(criterion='initial observation stable if all operator p99 relative changes <= 25%; not a frozen quantization range',passed=max(vals)<=.25,max_p99_relative_change=max(vals),per_tensor=changes)
