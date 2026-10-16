import argparse
import json
import subprocess
import numpy as np
from .common import ROOT, REPO, ASSETS, OUT, save_json, sha256, array_hash, read_manifest
from .data import waveform, waveform_path, LABELS
from .compare import compare, first_divergence, accuracy_delta

def batch(rows):
    arrays=[waveform(r) for r in rows]
    assert all(array_hash(x)==r['waveform_sha256'] for x,r in zip(arrays,rows))
    return np.stack(arrays)

def smoke(ref):
    from .reference import FLOAT_ATOL,FLOAT_RTOL
    from . import replay
    rows=read_manifest('smoke.jsonl')
    arrays=batch(rows)
    results=ref.run(arrays,True)
    assert results['mfcc'].shape==(48,98,40) and results['x0'].shape==(48,99,64) and results['y'].shape==(48,99,64) and results['logits'].shape==(48,12)
    assert all(np.isfinite(v).all() for v in results.values())
    assert np.count_nonzero(arrays[:4])==0
    repeat=ref.run(arrays)
    repeated=compare(results['logits'],repeat['logits'],mode='bits')
    assert repeated['passed']
    x0=ref.frontend_float(arrays)
    y=ref.encoder_float(x0)
    logits=ref.classifier_float(y)
    split=compare(results['logits'],logits,atol=FLOAT_ATOL,rtol=FLOAT_RTOL)
    assert split['passed'],split
    parameter_path=OUT/'parameters/fp32.npz'
    with np.load(parameter_path) as z:
        params={n:z[n] for n in z.files}
    ry,layer_outputs=replay.encoder_float(results['x0'],params)
    rlogits=replay.classifier_float(ry,params)
    replay_comparisons={f'L{i+1:02d}':compare(results[f'L{i+1:02d}/official_output'],x,atol=FLOAT_ATOL,rtol=FLOAT_RTOL) for i,x in enumerate(layer_outputs)}
    replay_comparisons['classifier']=compare(results['logits'],rlogits,atol=FLOAT_ATOL,rtol=FLOAT_RTOL)
    assert all(c['passed'] for c in replay_comparisons.values()),replay_comparisons
    decomposition={f'L{i:02d}':compare(results[f'L{i:02d}/official_output'],results[f'L{i:02d}/ln2'],atol=FLOAT_ATOL,rtol=FLOAT_RTOL) for i in range(1,13)}
    assert all(c['passed'] for c in decomposition.values()),decomposition
    # Decode through TensorFlow itself and verify the WAV implementation, including short input.
    import tensorflow as tf
    with tf.Graph().as_default(), tf.compat.v1.Session() as s:
        ph=tf.compat.v1.placeholder(tf.string,[])
        dec=tf.audio.decode_wav(ph,desired_channels=1,desired_samples=16000).audio
        real=[r for r in rows if not r['generated_silence']]
        for r in real:
            got=s.run(dec,{ph:waveform_path(r).read_bytes()}).ravel()
            assert np.array_equal(got,waveform(r))
    metadata={}
    # Three samples: silence plus known and unknown; all 12 layers and all checkpoints.
    indices=[0,4,8]
    for ix in indices:
        pack={n:a[ix] for n,a in results.items()}
        path=OUT/f'vectors/{rows[ix]["sample_id"].replace(":","_")}.npz'
        path.parent.mkdir(parents=True,exist_ok=True)
        np.savez_compressed(path,**pack)
        metadata[path.name]=dict(sample_id=rows[ix]['sample_id'],waveform_sha256=rows[ix]['waveform_sha256'],tensors={n:dict(shape=list(a.shape),dtype=str(a.dtype),axes=(['query_token','key_token'] if n.endswith(('/qk','/score','/softmax')) else ['token','ffn_feature'] if n.endswith(('/ffn1','/gelu')) else ['token','feature'] if a.ndim==2 else ['class'] if n.endswith('logits') else [f'axis_{i}' for i in range(a.ndim)]),sha256=array_hash(a),source='official restored model; layer '+(n.split('/')[0] if n.startswith('L') else 'boundary')) for n,a in pack.items()})
    save_json(OUT/'vectors/layout.json',metadata)
    save_json(OUT/'smoke.json',dict(passed=True,samples=len(rows),manifest_sha256=sha256(OUT/'manifests/smoke.jsonl'),repeatability=repeated,split_reconnect=split,replay=replay_comparisons,decomposition=decomposition,decoder_equivalence_samples=len(real),prediction_agreement=bool(np.array_equal(results['logits'].argmax(-1),rlogits.argmax(-1))),float_atol=FLOAT_ATOL,float_rtol=FLOAT_RTOL))
    print('smoke, split, all-layer parameter-only replay PASS',flush=True)

def evaluate(ref):
    rows=read_manifest('validation.jsonl')
    logits=[]; split=[]
    for start in range(0,len(rows),32):
        out=ref.run(batch(rows[start:start+32]))
        logits.append(out['logits']); split.append(out['split_logits'])
        assert np.isfinite(out['logits']).all()
        if start%512==0: print('validation',start,'/',len(rows),flush=True)
    logits=np.concatenate(logits); split=np.concatenate(split)
    labels=np.array([r['label_id'] for r in rows]); predictions=logits.argmax(-1)
    from .reference import FLOAT_ATOL,FLOAT_RTOL
    consistency=compare(logits,split,atol=FLOAT_ATOL,rtol=FLOAT_RTOL)
    assert consistency['passed']
    matrix=np.zeros((12,12),int)
    np.add.at(matrix,(labels,predictions),1)
    report=dict(passed=True,samples=len(rows),manifest_sha256=sha256(OUT/'manifests/validation.jsonl'),top1_percent=float(np.mean(labels==predictions)*100),correct=int((labels==predictions).sum()),labels=LABELS,confusion_matrix_rows_true_columns_predicted=matrix.tolist(),per_class={LABELS[i]:dict(samples=int(matrix[i].sum()),correct=int(matrix[i,i]),accuracy_percent=float(matrix[i,i]/matrix[i].sum()*100)) for i in range(12)},split_consistency=consistency,scope='full frozen validation list; not official 600 and not README accuracy',same_classifier_delta=accuracy_delta(labels,logits,split))
    save_json(OUT/'validation.json',report)
    save_json(OUT/'misclassified.json',[dict(sample_id=r['sample_id'],relative_path=r['relative_path'],truth=int(t),prediction=int(p),logits=l.tolist()) for r,t,p,l in zip(rows,labels,predictions,logits) if t!=p])
    np.savez_compressed(OUT/'validation_predictions.npz',sample_id=np.array([r['sample_id'] for r in rows]),label=labels,logits=logits,prediction=predictions)
    print('full validation PASS; Top-1',report['top1_percent'],flush=True)

def calibrate(ref):
    from .stats import Observer,stability
    observer=Observer(); rows=read_manifest('calibration.jsonl'); previous=None
    for start in range(0,len(rows),16):
        out=ref.run(batch(rows[start:start+16]),True)
        for n,a in out.items():
            if not n.endswith('official_output'): observer.add(n,a)
        if (start+16)%128==0: print('calibration',start+16,'/',len(rows),flush=True)
        if start+16==512:
            previous=observer.report(); save_json(OUT/'calibration_0512.json',previous)
    report=observer.report()
    stable=stability(previous,report)
    assert all(not t['nan_count'] and not t['inf_count'] for t in report['tensors'].values())
    report.update(passed=True,samples=len(rows),source_split='training',augmentation=False,manifest_sha256=sha256(OUT/'manifests/calibration.jsonl'),stability_512_to_1024=stable,range_policy='Initial observation only; final numerical scales not frozen')
    save_json(OUT/'calibration.json',report)
    print('calibration PASS; stability',stable['passed'],'max p99 relative change',stable['max_p99_relative_change'],flush=True)

def assets():
    old=json.loads((ROOT/'provenance/kwt1_sha256.json').read_text())
    for n,h in old.items(): assert sha256(ASSETS/n)==h,n
    paths=list(REPO.rglob('*.py'))+list(ASSETS.glob('best_weights*'))+[ASSETS/'flags.json',ASSETS/'flags.txt',ASSETS/'labels.txt',REPO/'LICENSE.txt',ROOT/'docs/软件模型前置工作清单.md',ROOT/'f8732a6ebb0442b1986eeec83a4bf6db.pdf']
    save_json(OUT/'assets.json',{str(p.relative_to(ROOT)).replace('\\','/'):dict(bytes=p.stat().st_size,sha256=sha256(p)) for p in paths if p.is_file()})
    # The reviewed dependency lock is an input, never rewritten by evaluation.
    save_json(OUT/'installed_dependencies.json',dict(packages=subprocess.check_output([__import__('sys').executable,'-m','pip','freeze','--all'],text=True).splitlines()))

def main():
    p=argparse.ArgumentParser();p.add_argument('action',choices=['smoke','evaluate','calibrate','all']);a=p.parse_args()
    from .reference import Reference
    assets(); ref=Reference(); ref.export()
    try:
        if a.action in ['all','smoke']:smoke(ref)
        if a.action in ['all','evaluate']:evaluate(ref)
        if a.action in ['all','calibrate']:calibrate(ref)
    finally:ref.close()

if __name__=='__main__':main()
