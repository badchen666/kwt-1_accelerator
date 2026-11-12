"""Independent pre-CTS pin-charge upper check, without invoking an EDA license."""
from common import *
import re
from collections import Counter
from functools import lru_cache

LIBS=[Path('/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.lib'),
      Path('/home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.lib'),
      Path('/home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.lib')]


def libraries():
    result={}
    for p in LIBS:
        s=p.read_text();assert re.search(r'capacitive_load_unit\s*\(\s*1(?:\.0+)?\s*,\s*pf\s*\)',s,re.I),p
        cells=list(re.finditer(r'\bcell\s*\(\s*([^\s)]+)\s*\)\s*\{',s))
        for i,m in enumerate(cells):
            body=s[m.end():cells[i+1].start() if i+1<len(cells) else len(s)]
            pins=list(re.finditer(r'(?<!pg_)\bpin\s*\(\s*([^\s)]+)\s*\)\s*\{',body))
            cc=0.;all_inputs=0.;num=0
            for j,pin in enumerate(pins):
                t=body[pin.end():pins[j+1].start() if j+1<len(pins) else len(body)]
                if not re.search(r'\bdirection\s*:\s*input\s*;',t):continue
                cap=re.findall(r'\b(?:capacitance|rise_capacitance|fall_capacitance)\s*:\s*([\deE+.-]+)\s*;',t)
                c=max(map(float,cap),default=0.);all_inputs+=c
                if re.search(r'\bclock\s*:\s*true\s*;',t):cc+=c;num+=1
            result[m[1]]=dict(clock_cap_pf=cc,input_cap_pf=all_inputs,clock_pins=num)
    return result


def count(path,libs):
    s=path.read_text();mods={m[1]:m[2] for m in re.finditer(r'\bmodule\s+(\S+)\s*\((.*?)\bendmodule',s,re.S)}
    graph={}
    for name,body in mods.items():
        refs=[]
        for m in re.finditer(r'^\s*(\S+)\s+(\S+)\s*\(',body,re.M):
            if m[1] in libs or m[1] in mods or m[1]=='shared_sram_512kbyte':refs.append(m[1])
        graph[name]=Counter(refs)
    @lru_cache(None)
    def total(module,in_clock_gate=False):
        gate=in_clock_gate or module.startswith(('SNPS_CLOCK_GATE','encoder_module_clk_gate','encoder_idle_clk_gate'))
        if module in libs:
            l=libs[module]
            return (l['clock_cap_pf'],max(0.,l['input_cap_pf']-l['clock_cap_pf']) if gate else 0.,l['clock_pins'],int(module=='RAMSP128X16'),int(module=='RAMTP128X16'))
        if module=='shared_sram_512kbyte':return (0.,0.,0,0,0)
        assert module in graph,module
        values=[0.,0.,0,0,0]
        for ref,n in graph[module].items():
            for i,x in enumerate(total(ref,gate)):values[i]+=n*x
        return tuple(values)
    c,extra,n,sp,tp=total('dma_parallel_top')
    assert sp==132 and tp==8,(sp,tp)
    return dict(all_clock_pin_cap_upper_pf=c,gate_other_input_cap_upper_pf=extra,clock_pin_count=n,
                ramsp=sp,ramtp=tp,all_clock_pins_charging_at_root_frequency_upper_mw=(c+extra)*1.1**2*(1/6.667),
                note='Upper check for clock pin charging only: all clock pins assumed always active; adds all non-clock pin capacitance in gating modules conservatively. Excludes wire capacitance, clock buffer additions and cell-internal power.')


try:
    libs=libraries();data={}
    for name,p in [('baseline',SYNTH/'netlist/dma_parallel_top_mapped.v'),('final',ROOT/'final/synthesis_timing_fixed/netlist/dma_parallel_top_mapped.v')]:data[name]=count(p,libs)
    (ROOT/'clock_inclusive_review/pin_capacitance_upper_check.json').write_text(json.dumps(data,indent=2))
    status('clock_pin_capacitance','COMPLETED');print(json.dumps(data))
except Exception as e:
    status('clock_pin_capacitance','FAILED',error=repr(e));raise
