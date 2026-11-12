"""Retain the rejected mapping attempt and fix the characterized ICG binding."""
from common import *
import shutil

p=ROOT/'optimized/source/rtl/common/encoder_module_clk_gate.sv'
s=p.read_text();assert s.count('CLKLAHAQV0_12TH40')==1
old=ROOT/'optimized/synthesis'
assert old.exists()
old.rename(ROOT/'optimized/synthesis_rejected_icg_config')
shutil.copy2(p,ROOT/'optimized/synthesis_rejected_icg_config/encoder_module_clk_gate.sv')
p.write_text(s.replace('CLKLAHAQV0_12TH40','CLKLANAQV0_12TH40'))
manifest=ROOT/'optimized/changes.json';data=json.loads(manifest.read_text())
data['rtl/common/encoder_module_clk_gate.sv']['after_sha256']=sha(p)
manifest.write_text(json.dumps(data,indent=2))
(ROOT/'optimized/mapping_correction.json').write_text(json.dumps(dict(
    rejected_cell='CLKLAHAQV0_12TH40, latch_negedge_postcontrol',
    selected_cell='CLKLANAQV0_12TH40, latch_posedge_postcontrol',
    output_function='(M | TE) & CK',test_enable=0,
    auto_register_gating='low-transparent latch plus AND, no synthesized test port',
    functional_simulation_model_changed=False),indent=2))
run(['python3',ROOT/'synthesis_runner.py'],ROOT/'synthesis_retry.launcher.log')
