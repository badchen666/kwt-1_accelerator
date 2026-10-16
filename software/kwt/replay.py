"""Independent NumPy/SciPy replay: only exported arrays, no Keras objects."""
import numpy as np
from scipy.special import erf

def layer_float(x,p,i):
    prefix=f'L{i:02d}/'
    def w(n): return p[prefix+n]
    def dense(a,n):
        y=a@w(n+'/kernel')
        return y+w(n+'/bias') if prefix+n+'/bias' in p else y
    def ln(a,n):
        mean=np.mean(a,axis=-1,keepdims=True)
        variance=np.mean((a-mean)**2,axis=-1,keepdims=True)
        return (a-mean)/np.sqrt(variance+np.float32(1e-6))*w(n+'/gamma')+w(n+'/beta')
    q,k,v=[dense(x,n) for n in ['q','k','v']]
    score=(q@k.swapaxes(-1,-2))/np.float32(8)
    ex=np.exp(score-score.max(axis=-1,keepdims=True))
    prob=ex/ex.sum(axis=-1,keepdims=True)
    h=ln(x+dense(prob@v,'projection'),'ln1')
    z=dense(h,'ffn1')
    z=np.float32(.5)*z*(np.float32(1)+erf(z/np.sqrt(np.float32(2))))
    return ln(h+dense(z,'ffn2'),'ln2').astype(np.float32)

def encoder_float(x,p):
    outputs=[]
    for i in range(1,13):
        x=layer_float(x,p,i); outputs.append(x)
    return x,outputs

def classifier_float(y,p):
    return y[:,0]@p['classifier/kernel']+p['classifier/bias']
