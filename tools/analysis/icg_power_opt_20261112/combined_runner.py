"""Validate real E203 WFI plus a persistent completion/error interrupt."""
from common import *
import importlib.util, shutil


def firmware():
    spec=importlib.util.spec_from_file_location('rv',V1/'source/tools/gen_e203_firmware.py')
    rv=importlib.util.module_from_spec(spec);spec.loader.exec_module(rv)
    cfg=json.loads((V4/'summary.json').read_text())['winner']['config']
    original=[int(w,16) for w in Path(cfg['path']).read_text().split()]
    prefix=original[:-12]
    # MEIE=1, global MIE=0: the persistent IRQ wakes WFI without trap entry.
    tail=[rv.lui(4,1),rv.addi(4,4,-2048),(0x304<<20)|(4<<15)|(2<<12)|0x73,
          (0x300<<20)|(8<<15)|(7<<12)|0x73]
    tail+=original[-12:-9] # descriptor base and NICE doorbell
    sleep=len(tail)*4;tail+=[0x10500073,original[-9],rv.andi(3,2,4)]
    error_branch=len(tail);tail+=[0]
    tail+=[rv.andi(2,2,2)]
    tail+=[rv.branch(0,2,0,sleep-len(tail)*4)]
    complete=len(tail)*4
    tail[error_branch]=rv.branch(1,3,0,complete-error_branch*4)
    tail+=original[-4:]
    p=ROOT/'combined/firmware_wfi.hex';p.write_text(''.join(f'{w:08x}\n' for w in prefix+tail))
    (ROOT/'combined/firmware_wfi.json').write_text(json.dumps(dict(copy_prefix_words=len(prefix),tail_words=len(tail),
               source=cfg['path'],sha256=sha(p),mie_meie=True,mstatus_mie=False,
               wake_irq='seq_done || seq_error',sleep_pc=hex(0x80000000+len(prefix)*4+sleep)),indent=2))
    return p


try:
    while not (ROOT/'optimized/regression.json').exists():
        p=ROOT/'optimized.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('optimized regression failed')
        status('combined','WAITING_FOR_OPTIMIZED_RTL');time.sleep(15)
    src=ROOT/'combined/source';shutil.copytree(ROOT/'optimized/source',src)
    for rel in ('rtl/e203/encoder_e203_top.sv','sim/encoder_e203_cpu_copy_platform.sv'):
        p=src/rel;s=p.read_text();assert s.count(".ext_irq_a(1'b0)")==1
        p.write_text(s.replace(".ext_irq_a(1'b0)",'.ext_irq_a(seq_done || seq_error)'))
    fw=firmware()
    status('combined','BUILDING_WFI_MODEL');sim=build('combined')
    # Override only firmware; data packing, feeder and CPU copy loop are exact.
    import common
    original_env=common.firmware_env
    common.firmware_env=lambda:dict(original_env(),CPU_COPY_FIRMWARE=str(fw))
    summary=regression('combined',sim)
    assert summary['total_cycles']<2250000,summary['total_cycles']
    status('combined','SAIF_SAMPLING_PASS',total_cycles=summary['total_cycles'])
except Exception as e:
    status('combined','FAILED',error=repr(e));raise
