"""Differentially test burst/gap/drain/bank-switch behaviour against baseline RTL."""
from common import *

CPP=r'''
#include "Vmxfp8_4mxe_top.h"
#include "verilated.h"
#include <random>
#include <fstream>
#include <iostream>
#include <stdexcept>

int main(int argc,char** argv) {
  Verilated::commandArgs(argc,argv);Vmxfp8_4mxe_top d;std::mt19937 rng(0x261112);
  std::ofstream out(argv[1]);uint64_t cycle=0,fp=0,acc=0;
  auto tick=[&]() {
    d.clk=0;d.eval();Verilated::timeInc(1);
    d.clk=1;d.eval();Verilated::timeInc(1);++cycle;
    if(d.valid_out || d.acc65_valid_out) {
      out<<std::dec<<cycle<<' '<<unsigned(d.valid_out)<<' '<<unsigned(d.acc65_valid_out)<<' ';
      if(d.valid_out) {
        if(d.valid_out!=3)throw std::runtime_error("partial FP32 valid");++fp;
        out<<unsigned(d.fp32_row_group)<<' '<<unsigned(d.fp32_col_tile)<<' '
           <<unsigned(d.fp32_row_valid)<<' '<<unsigned(d.fp32_col_valid)<<' '<<unsigned(d.fp32_last)<<' ';
        for(int i=0;i<4;++i)out<<std::hex<<d.data_out[i]<<' ';
      }
      if(d.acc65_valid_out) {
        ++acc;out<<std::dec<<unsigned(d.acc65_row_group)<<' '<<unsigned(d.acc65_col_tile)<<' '
          <<unsigned(d.acc65_row_valid)<<' '<<unsigned(d.acc65_col_valid)<<' '<<unsigned(d.acc65_last)<<' '
          <<unsigned(d.acc65_is_nan)<<' '<<unsigned(d.acc65_is_overflow)<<' ';
        for(int i=0;i<9;++i)out<<std::hex<<d.acc65_sum_out[i]<<' ';
      }
      out<<'\n';
    }
  };
  auto fill=[&](unsigned bank,unsigned addr) {
    d.activation_reuse_buffer_wr_en=1;d.weight_reuse_buffer_wr_en=1;
    d.activation_reuse_buffer_wr_bank=bank;d.weight_reuse_buffer_wr_bank=bank;
    d.activation_reuse_buffer_wr_addr=addr;d.weight_reuse_buffer_wr_addr=addr;
    for(int i=0;i<16;++i){d.activation_in[i]=rng();d.weight_in[i]=rng();}
    // Include zero, tiny, finite and NaN E8M0 scales and arbitrary FP8 bits.
    d.scale_activation_in=rng();d.scale_weight_in=rng();
  };
  d.rst_n=0;d.valid_in=0;d.last_in=0;
  d.activation_reuse_buffer_wr_en=0;d.weight_reuse_buffer_wr_en=0;
  for(int i=0;i<6;++i)tick();d.rst_n=1;
  for(int session=0;session<24;++session) {
    d.result_fmt=session&1;d.valid_in=0;
    for(unsigned b=0;b<2;++b)for(unsigned a=0;a<128;++a){fill(b,a);tick();}
    unsigned bank=0;
    for(unsigned tile=0;tile<96;++tile) {
      if(tile%8==0)bank^=1;
      d.activation_reuse_buffer_bank=bank;d.weight_reuse_buffer_bank=bank;
      unsigned k=2u<<(rng()%3);
      d.activation_reuse_buffer_rd_base=(rng()%16)*8;
      d.weight_reuse_buffer_rd_base=(rng()%16)*8;
      d.tile_row_group=rng()%50;d.tile_col_tile=rng()%128;
      d.tile_row_valid=rng()%4;d.tile_col_valid=rng()%4;d.tile_last=(tile==95);
      for(unsigned block=0;block<k;++block) {
        unsigned gap=(tile%12==0 && block==0)?100:rng()%10;
        d.valid_in=0;
        for(unsigned j=0;j<gap;++j) {
          // Concurrent writes target the inactive bank only.
          if(rng()%3==0)fill(bank^1,rng()%128);
          else {d.activation_reuse_buffer_wr_en=0;d.weight_reuse_buffer_wr_en=0;}
          d.last_in=rng()&1;tick();
        }
        d.activation_reuse_buffer_wr_en=0;d.weight_reuse_buffer_wr_en=0;
        d.valid_in=1;d.last_in=(block+1==k);tick();
      }
    }
    d.valid_in=0;d.last_in=0;d.activation_reuse_buffer_wr_en=0;d.weight_reuse_buffer_wr_en=0;
    for(int j=0;j<40;++j)tick();
  }
  if(fp!=1152 || acc!=1152)throw std::runtime_error("output count mismatch");
  std::cout<<"MXE_RANDOM_GAP_BANK_DRAIN_PASS cycles="<<cycle<<" fp32="<<fp<<" acc65="<<acc<<'\n';
}
'''

try:
    (ROOT/'mxe_unit.cpp').write_text(CPP)
    for name in ('baseline','optimized'):
        status('unit','BUILDING',variant=name)
        src=ROOT/name/'source';out=ROOT/name/'unit';out.mkdir(exist_ok=False)
        cmd=['verilator','--cc','--exe','--build','-j','3','--sv','--timing',
             '--top-module','mxfp8_4mxe_top','--Mdir',out/'build','-CFLAGS','-std=c++14 -O2',
             '-Wno-fatal','-Wno-WIDTH','-Wno-PINMISSING','-Wno-TIMESCALEMOD',
             '+define+USE_ACC+ENCODER_N6+ENCODER_FULL+ENCODER_GELU_RTL','+define+DISABLE_SV_ASSERTION=1',
             '-I../attention_top/rtl/softmax','-I../rtl/gelu','-I../third_party/hbirdv2/rtl/e203/core',
             '-F','../filelists/encoder_e203_cpu_copy.f',ROOT/'mxe_unit.cpp']
        run(cmd,out/'build.log',cwd=src/'sim')
        run([out/'build/Vmxfp8_4mxe_top',out/'outputs.txt'],out/'run.log')
    a=ROOT/'baseline/unit/outputs.txt';b=ROOT/'optimized/unit/outputs.txt'
    assert a.read_bytes()==b.read_bytes(),'unit differential mismatch'
    result=dict(status='MXE_RANDOM_GAP_BANK_DRAIN_DIFFERENTIAL_PASS',seed='0x261112',
                fp32_tiles=1152,acc65_tiles=1152,bit_exact=True,
                workloads=['arbitrary FP8 including special values','2/4/8 K-block streams',
                           'random 0..9 cycle gaps and 100 cycle idle gaps','inactive bank concurrent writes',
                           'active bank switches','40 cycle pipeline drain and result format changes'],
                outputs_sha256=sha(a))
    (ROOT/'unit_audit.json').write_text(json.dumps(result,indent=2));status('unit','COMPLETED')
except Exception as e:
    status('unit','FAILED',error=repr(e));raise
