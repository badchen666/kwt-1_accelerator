"""Failure-injection checks for the acceptance infrastructure."""
import unittest
import numpy as np
from .compare import compare,accuracy_delta,first_divergence
from .numeric import run_numeric_encoder
from .stats import Observer
from .common import OUT,save_json

class Tests(unittest.TestCase):
    def test_bits_signed_zero(self):
        a=np.array([0.],np.float32);b=np.array([-0.],np.float32)
        self.assertTrue(compare(a,b)['passed'])
        self.assertFalse(compare(a,b,mode='bits')['passed'])
    def test_float_nonfinite(self):
        self.assertFalse(compare(np.array([0.,1.]),np.array([0.,np.nan]))['passed'])
        self.assertFalse(compare(np.array([np.inf]),np.array([np.inf]))['passed'])
    def test_first_location(self):
        a=np.zeros((3,4),np.int32);b=a.copy();b[2,1]=1
        self.assertEqual(compare(a,b,mode='bits')['first_difference'],[2,1])
    def test_dtype_and_shape_fail(self):
        with self.assertRaises(ValueError):compare(np.zeros(2),np.zeros(3))
        with self.assertRaises(ValueError):compare(np.zeros(2,np.int16),np.zeros(2,np.int32),mode='bits')
    def test_first_operator(self):
        a={'L01/q':np.zeros(2),'L02/score':np.ones(2)}
        b={'L01/q':np.zeros(2),'L02/score':np.array([1,2])}
        self.assertEqual(first_divergence(a,b)['name'],'L02/score')
    def test_percentage_points(self):
        a=np.array([[1,0],[0,1]]);b=np.array([[1,0],[1,0]])
        r=accuracy_delta([0,1],a,b)
        self.assertEqual(r['drop_percentage_points'],50)
        self.assertFalse(r['graduate_accuracy_gate'])
    def test_backend_no_fallback(self):
        with self.assertRaises(NotImplementedError):run_numeric_encoder(np.zeros((99,64)))
    def test_events(self):
        r=compare(np.zeros(2),np.zeros(2),saturation_count=4,overflow_count=3)
        self.assertEqual((r['saturation_count'],r['overflow_count']),(4,3))
    def test_streaming_moments_histogram(self):
        o=Observer();a=np.array([[-3.,0.,1.],[2.,4.,np.nan]])
        o.add('score',a[:1]);o.add('score',a[1:])
        r=o.report()['tensors']['score'];f=a[np.isfinite(a)]
        self.assertAlmostEqual(r['mean'],f.mean());self.assertAlmostEqual(r['std'],f.std())
        self.assertEqual(sum(r['histogram_counts']),5);self.assertEqual(r['nan_count'],1)

def vectors():
    rng=np.random.RandomState(59185);arrays={};details={}
    for n in [64,99,256]:
        for name,a,b in [('zero',np.zeros(n),np.ones(n)),('cancel',np.where(np.arange(n)%2,1.,-1.),np.ones(n)),('random',rng.uniform(-8,8,n),rng.uniform(-8,8,n)),('large',np.full(n,32767.),np.full(n,32767.))]:
            a=a.astype(np.float32);b=b.astype(np.float32);key=f'K{n}/{name}'
            arrays[key+'/a']=a;arrays[key+'/b']=b;arrays[key+'/fp64_sum']=np.array(np.sum(a.astype(np.float64)*b.astype(np.float64)))
            details[key]=dict(length=n,mathematical_sum_fp64=float(arrays[key+'/fp64_sum']),policy='format-independent input; final encoded golden depends on rounding, accumulation and overflow contract')
    np.savez_compressed(OUT/'dot_boundary_vectors.npz',**arrays)
    save_json(OUT/'dot_boundary_vectors.json',details)

if __name__=='__main__':
    result=unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Tests))
    vectors()
    save_json(OUT/'selftest.json',dict(passed=result.wasSuccessful(),tests=result.testsRun,failures=len(result.failures),errors=len(result.errors)))
    raise SystemExit(not result.wasSuccessful())
