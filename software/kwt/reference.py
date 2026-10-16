"""Original pinned model, reused-layer observation and canonical FP32 export."""
import os
os.environ.setdefault('CUDA_VISIBLE_DEVICES','-1')
os.environ.setdefault('TF_ENABLE_ONEDNN_OPTS','0')
os.environ.setdefault('TF_CPP_MIN_LOG_LEVEL','2')
import sys
import json
import platform
import subprocess
from argparse import Namespace
import numpy as np
from .common import ROOT, REPO, ASSETS, OUT, SHA, save_json, array_hash, sha256
sys.path.insert(0,str(REPO))
import tensorflow as tf
import tensorflow_addons as tfa
from kws_streaming.models import utils as _official_utils  # registry-first avoids upstream circular import
from kws_streaming.models import kws_transformer

FLOAT_ATOL=2e-4
FLOAT_RTOL=2e-4

class Reference:
    def __init__(self):
        snapshot=ROOT/'software/upstream_snapshot.json'
        if snapshot.exists():
            provenance=json.loads(snapshot.read_text(encoding='utf-8'))
            assert provenance['commit']==SHA
            for name,expected in provenance['files'].items():
                assert sha256(ROOT/name)==expected, 'upstream asset changed: '+name
        if (REPO/'.git').exists():
            assert subprocess.check_output(['git','-C',str(REPO),'rev-parse','HEAD'],text=True).strip()==SHA
        else:
            assert snapshot.exists(),'archived source snapshot provenance required'
        self.flags=json.loads((ASSETS/'flags.json').read_text())
        self.flags.setdefault('prenorm',False)
        self.flags.setdefault('approximate_gelu',False)
        self.flags.update(train=0,training=False,batch_size=None,distill_teacher_json='',
            use_spec_augment=0,use_spec_cutout=0,time_shift_ms=0.0,sp_time_shift_ms=0.0,
            resample=0.0,sp_resample=0.0,volume_resample=0.0,background_frequency=0.0,background_volume=0.0)
        self.graph=tf.Graph()
        self.sess=tf.compat.v1.Session(graph=self.graph,config=tf.compat.v1.ConfigProto(intra_op_parallelism_threads=4,inter_op_parallelism_threads=2,device_count={'GPU':0}))
        with self.graph.as_default(), self.sess.as_default():
            tf.compat.v1.keras.backend.set_session(self.sess)
            tf.compat.v1.set_random_seed(59185)
            self.model=kws_transformer.model(Namespace(**self.flags))
            self.input=self.model.input
            self.logits=self.model.outputs[0]
            self.feature=self.model.layers[1]
            self.encoder=next(l for l in self.model.layers if hasattr(l,'enc_layers'))
            self.head=self.model.layers[-1]
            self.sess.run(tf.compat.v1.global_variables_initializer())
            # Poison every trainable variable before restore: missing weights cannot remain random.
            self.sess.run([v.assign(tf.fill(v.shape,tf.constant(float('nan'),v.dtype))) for v in self.model.trainable_weights])
            status=self.model.load_weights(str(ASSETS/'best_weights'))
            status.expect_partial()  # training optimizer slots are audited and excluded below
            status.assert_existing_objects_matched()
            values=self.sess.run(self.model.weights)
            assert all(np.isfinite(v).all() for v in values), 'unrestored/nonfinite variable'
            checkpoint=tf.train.load_checkpoint(str(ASSETS/'best_weights'))
            mapping={}
            def add(path,var): mapping[path+'/.ATTRIBUTES/VARIABLE_VALUE']=var
            prefix='layer_with_weights-0/'
            for n in ['class_emb','pos_emb']:add(prefix+n,getattr(self.encoder,n))
            for n in ['kernel','bias']:add(prefix+'patch_proj/'+n,getattr(self.encoder.patch_proj,n))
            for i,l in enumerate(self.encoder.enc_layers):
                root=prefix+f'enc_layers/{i}/'
                for name,d in [('att/query_dense',l.att.query_dense),('att/key_dense',l.att.key_dense),('att/value_dense',l.att.value_dense),('att/combine_heads',l.att.combine_heads),('ffn/layer_with_weights-0',l.ffn.layers[0]),('ffn/layer_with_weights-1',l.ffn.layers[2])]:
                    add(root+name+'/kernel',d.kernel)
                    if d.use_bias:add(root+name+'/bias',d.bias)
                for n in ['layernorm1','layernorm2']:
                    for k in ['gamma','beta']:add(root+n+'/'+k,getattr(getattr(l,n),k))
            for n in ['kernel','bias']:add('layer_with_weights-1/layer_with_weights-0/'+n,getattr(self.head.layers[0],n))
            names=checkpoint.get_variable_to_shape_map()
            excluded=[n for n in names if n.startswith('optimizer/') or '/.OPTIMIZER_SLOT/' in n or n=='_CHECKPOINTABLE_OBJECT_GRAPH']
            assert set(names)-set(excluded)==set(mapping),'unaccounted checkpoint model tensor'
            assert {v.ref() for v in mapping.values()}=={v.ref() for v in self.model.weights},'unaccounted model variable'
            direct_checks=[]
            for n,v in mapping.items():
                expected=checkpoint.get_tensor(n); actual=self.sess.run(v)
                assert expected.shape==actual.shape and expected.dtype==actual.dtype and np.array_equal(expected,actual),n
                direct_checks.append(dict(checkpoint=n,variable=v.name,sha256=array_hash(actual)))
            self.restoration=dict(passed=True,assert_existing_objects_matched=True,all_model_tensors_exact=True,poison_before_restore=True,
                excluded_training_state=excluded,direct_checkpoint_checks=direct_checks,
                trainable_variables=len(self.model.trainable_weights),variables=[dict(name=v.name,shape=list(a.shape),dtype=str(a.dtype),sha256=array_hash(a)) for v,a in zip(self.model.weights,values)],
                checkpoint_variables=[dict(name=n,shape=s) for n,s in tf.train.list_variables(str(ASSETS/'best_weights'))])
            self.mfcc=self.feature(self.input)
            x=self.encoder.patch_proj(self.mfcc)
            cls=tf.broadcast_to(self.encoder.class_emb,[tf.shape(x)[0],1,64])
            self.x0=tf.concat([cls,x],1)+self.encoder.pos_emb
            x=self.x0
            self.checkpoints={}
            self.layer_outputs=[]
            for i,layer in enumerate(self.encoder.enc_layers):
                prefix=f'L{i+1:02d}/'
                c={}
                c['input']=x
                q=layer.att.query_dense(x); k=layer.att.key_dense(x); v=layer.att.value_dense(x)
                c.update(q=q,k=k,v=v)
                c['qk']=tf.matmul(q,k,transpose_b=True)
                c['score']=c['qk']/8.0
                c['softmax']=tf.nn.softmax(c['score'],axis=-1)
                c['pv']=tf.matmul(c['softmax'],v)
                c['projection']=layer.att.combine_heads(c['pv'])
                c['residual1']=x+c['projection']
                c['ln1_variance']=tf.math.reduce_variance(c['residual1'],axis=-1,keepdims=True)
                c['ln1']=layer.layernorm1(c['residual1'])
                c['ffn1']=layer.ffn.layers[0](c['ln1'])
                c['gelu']=layer.ffn.layers[1](c['ffn1'])
                c['ffn2']=layer.ffn.layers[2](c['gelu'])
                c['residual2']=c['ln1']+c['ffn2']
                c['ln2_variance']=tf.math.reduce_variance(c['residual2'],axis=-1,keepdims=True)
                c['ln2']=layer.layernorm2(c['residual2'])
                # Independent original layer call, preserving actual attention head math.
                x,_=layer(x,training=False)
                self.layer_outputs.append(x)
                self.checkpoints.update({prefix+n:v for n,v in c.items()})
            self.y=x
            self.split_logits=self.head(self.y[:,0])
            self.x0_input=tf.compat.v1.placeholder(tf.float32,[None,99,64],name='encoder_boundary_input')
            z=self.x0_input
            for l in self.encoder.enc_layers:
                z,_=l(z,training=False)
            self.encoder_output=z
            self.y_input=tf.compat.v1.placeholder(tf.float32,[None,99,64],name='classifier_boundary_input')
            self.classifier_output=self.head(self.y_input[:,0])
        self.sess.graph.finalize()

    def frontend_float(self,waveforms):
        return self.sess.run(self.x0,{self.input:waveforms})

    def encoder_float(self,x0):
        return self.sess.run(self.encoder_output,{self.x0_input:x0})

    def classifier_float(self,y):
        return self.sess.run(self.classifier_output,{self.y_input:y})

    def run(self,waveforms,observe=False):
        fetch=dict(logits=self.logits,mfcc=self.mfcc,x0=self.x0,y=self.y,split_logits=self.split_logits)
        if observe:
            fetch.update(self.checkpoints)
            fetch.update({f'L{i+1:02d}/official_output':x for i,x in enumerate(self.layer_outputs)})
        return self.sess.run(fetch,{self.input:waveforms})

    def export(self):
        p={}
        for i,l in enumerate(self.encoder.enc_layers):
            prefix=f'L{i+1:02d}/'
            for name,dense in [('q',l.att.query_dense),('k',l.att.key_dense),('v',l.att.value_dense),('projection',l.att.combine_heads),('ffn1',l.ffn.layers[0]),('ffn2',l.ffn.layers[2])]:
                p[prefix+name+'/kernel']=self.sess.run(dense.kernel)
                if dense.use_bias:
                    p[prefix+name+'/bias']=self.sess.run(dense.bias)
            for name,ln in [('ln1',l.layernorm1),('ln2',l.layernorm2)]:
                p[prefix+name+'/gamma']=self.sess.run(ln.gamma)
                p[prefix+name+'/beta']=self.sess.run(ln.beta)
        p['frontend/projection/kernel']=self.sess.run(self.encoder.patch_proj.kernel)
        p['frontend/projection/bias']=self.sess.run(self.encoder.patch_proj.bias)
        p['frontend/cls']=self.sess.run(self.encoder.class_emb)
        p['frontend/position']=self.sess.run(self.encoder.pos_emb)
        p['classifier/kernel']=self.sess.run(self.head.layers[0].kernel)
        p['classifier/bias']=self.sess.run(self.head.layers[0].bias)
        # Export fixed front-end coefficients as well as model variables.
        for i,w in enumerate(self.feature.weights):
            p[f'frontend/feature_weight_{i:02d}']=self.sess.run(w)
        for name,l in [('window',self.feature.windowing),('rdft',self.feature.mag_rdft_mel),('dct',self.feature.dct)]:
            for attr in ['window','windowing','real_dft_tensor','imag_dft_tensor','mel_weight_matrix','dct_weight_matrix','dct']:
                value=getattr(l,attr,None)
                if value is not None and (tf.is_tensor(value) or isinstance(value,np.ndarray)):
                    p[f'frontend/{name}/{attr}']=self.sess.run(value) if tf.is_tensor(value) else value
        (OUT/'parameters').mkdir(parents=True,exist_ok=True)
        np.savez_compressed(OUT/'parameters/fp32.npz',**p)
        metadata={n:dict(shape=list(a.shape),dtype=str(a.dtype),axes=(['input_feature','output_feature'] if n.endswith('/kernel') else ['feature'] if a.ndim==1 else ['batch','token','feature'] if a.ndim==3 else [f'axis_{i}' for i in range(a.ndim)]),sha256=array_hash(a),source='strictly restored official KWT-1; canonical logical layout') for n,a in p.items()}
        for n,m in metadata.items():
            if '/rdft/' in n:
                m['axes']=['frequency_bin','mel_bin'] if n.endswith('mel_weight_matrix') else ['frame_sample','frequency_bin']
            elif n.endswith('/dct'):m['axes']=['mel_bin','mfcc_feature']
            elif n.endswith('/window'):m['axes']=['frame_sample']
        save_json(OUT/'parameters/layout.json',dict(equation='Y = X @ W + b; row-major arrays; QK = Q @ K.T; score = QK/8',ln_epsilon=1e-6,gelu='0.5*x*(1+erf(x/sqrt(2)))',qkv_bias=False,projection_bias=True,full_encoder_shape=[99,64],tensors=metadata))
        save_json(OUT/'strict_restore.json',self.restoration)
        save_json(OUT/'inference_config.json',dict(flags=self.flags,device='CPU',gradient=False,optimizer=False,float_comparison=dict(atol=FLOAT_ATOL,rtol=FLOAT_RTOL),bit_comparison='exact raw dtype and bytes; no tolerance'))
        save_json(OUT/'environment.json',dict(python=sys.version,executable=sys.executable,platform=platform.platform(),tensorflow=tf.__version__,tensorflow_addons=tfa.__version__,numpy=np.__version__,devices=[str(d) for d in tf.config.list_physical_devices()],env={k:os.environ.get(k) for k in ['CUDA_VISIBLE_DEVICES','TF_ENABLE_ONEDNN_OPTS']},upstream_commit=SHA))
        return p

    def close(self):
        self.sess.close()
