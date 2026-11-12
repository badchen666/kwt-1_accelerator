from pathlib import Path
import hashlib, json, os, subprocess, time

ROOT=Path(__file__).resolve().parent
V1=Path('/home/user005/work/encoder_e203_cpu_copy_20261112_v1')
V4=Path('/home/user005/work/encoder_e203_cpu_copy_dse_20261112_v4')
OLD=Path('/home/user005/work/encoder_top_2mxe_2lane/encoder_top_2mxe_2lane')
BASE=Path(json.loads((V1/'audit.json').read_text())['attempt'])/'layers'
SYNTH=OLD/'results/dc_full_encoder_smic40_150MHz/run_clkgate_20261110_150800'
TOOL=Path('/home/user005/tmp/vlenv/bin')
ENV=dict(os.environ,PATH=str(TOOL)+':'+os.environ['PATH'],
         VERILATOR_ROOT='/home/user005/tmp/vlenv/share/verilator',
         CXX=str(TOOL/'x86_64-conda-linux-gnu-g++'),CC=str(TOOL/'x86_64-conda-linux-gnu-gcc'))
SLOT='/home/user005/work/mxfp8_mxe/parameterized_kn/scripts/eda/with_eda_slot.sh'


def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def run(cmd, log, cwd=None, env=None):
    log=Path(log);log.parent.mkdir(parents=True,exist_ok=True)
    with log.open('wb') as f:
        subprocess.run([str(x) for x in cmd],cwd=cwd or ROOT,env=env or ENV,
                       stdout=f,stderr=subprocess.STDOUT,check=True)


def status(name, stage, **kwargs):
    obj=dict(stage=stage,updated_epoch=time.time(),**kwargs)
    (ROOT/(name+'.status.json')).write_text(json.dumps(obj,indent=2))
    print(name,stage,kwargs,flush=True)


def firmware_env():
    cfg=json.loads((V4/'summary.json').read_text())['winner']['config']
    return dict(ENV,CPU_COPY_MODE='range_overlap',COPY_SLOT_WORDS='832',
                CPU_COPY_FIRMWARE=cfg['path'],COPY_WAIT_PC=hex(cfg['wait']),
                COPY_RECORD_PC=hex(cfg['record']),COPY_END_PC=hex(cfg['end']),
                COPY_HOST_PIPELINE='1',E203_MAX_CYCLES='2000000')


def build(name):
    src=ROOT/name/'source';b=ROOT/name/'build'
    cmd=['verilator','--cc','--exe','--build','-j','4','--sv','--timing','--trace-saif',
         '--trace-max-array','256','--timescale','1ns/1ps','--top-module','encoder_e203_top',
         '--Mdir',str(b),'-CFLAGS','-std=c++14 -O2','-Wno-fatal','-Wno-WIDTH',
         '-Wno-PINMISSING','-Wno-TIMESCALEMOD','-Wno-DEFOVERRIDE',
         '+define+USE_ACC+ENCODER_N6+ENCODER_FULL+ENCODER_GELU_RTL',
         '+define+DISABLE_SV_ASSERTION=1','-I../attention_top/rtl/softmax',
         '-I../rtl/gelu','-I../third_party/hbirdv2/rtl/e203/core',
         '-F','../filelists/encoder_e203_cpu_copy.f',str(ROOT/'power_main.cpp')]
    run(cmd,ROOT/name/'build.log',cwd=src/'sim')
    return b/'Vencoder_e203_top'


def regression(name, sim, layers=range(12)):
    result=[]
    for i in layers:
        out=ROOT/name/'layers'/f'layer{i:02d}';out.mkdir(parents=True,exist_ok=False)
        env=dict(firmware_env(),POWER_SAIF=str(out/'full.saif'))
        run([sim,BASE/f'layer{i:02d}/image',BASE/f'layer{i:02d}/direct',out],out/'run.log',env=env)
        s=json.loads((out/'summary.json').read_text());assert s['status']=='E203_RTL_ENCODER_2X2_PASS'
        assert s['cpu_copy_bytes']==88425 and s['cpu_copy_writes']==23409
        result.append(dict(layer=i,**s,saif_sha256=sha(out/'full.saif')))
        (ROOT/name/'regression_partial.json').write_text(json.dumps(result,indent=2))
        status(name,'REGRESSION',completed=len(result),cycles=s['boot_to_complete_cycles'])
    total=sum(s['boot_to_complete_cycles'] for s in result)
    summary=dict(status='POWER_WORKLOAD_12LAYER_PASS',layers=result,total_cycles=total,
                 total_ms_150mhz=total/150000,throughput_12layer_s=150e6/total,
                 scope='Sum of 12 independently launched real E203 data-copy full-layer runs.',
                 priced_scope='Accelerator only; E203, ITCM/DTCM, external shared SRAM and clock distribution unpriced.')
    (ROOT/name/'regression.json').write_text(json.dumps(summary,indent=2))
    return summary
