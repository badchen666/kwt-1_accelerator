 /*                                                                      
 Copyright 2018-2020 Nuclei System Technology, Inc.                
                                                                         
 Licensed under the Apache License, Version 2.0 (the "License");         
 you may not use this file except in compliance with the License.        
 You may obtain a copy of the License at                                 
                                                                         
     http://www.apache.org/licenses/LICENSE-2.0                          
                                                                         
  Unless required by applicable law or agreed to in writing, software    
 distributed under the License is distributed on an "AS IS" BASIS,       
 WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 See the License for the specific language governing permissions and     
 limitations under the License.                                          
 */                                                                      
                                                                         
                                                                         
                                                                         
module e203_soc_top(
 input sysbus_load_valid,output sysbus_load_ready,input sysbus_load_read,
 input [31:0] sysbus_load_addr,sysbus_load_wdata,input [3:0] sysbus_load_wmask,
 output sysbus_load_rsp_valid,input sysbus_load_rsp_ready,
 output sysbus_load_rsp_error,output [31:0] sysbus_load_rsp_data,
`ifdef KWT_PLATFORM_LOADER
  // Existing DTCM external-agent interface exported for platform loading.
  // The accelerator DMA remains restricted to shared SRAM.
  input platform_load_valid,
  output platform_load_ready,
  input [`E203_DTCM_ADDR_WIDTH-1:0] platform_load_addr,
  input platform_load_read,
  input [31:0] platform_load_wdata,
  input [3:0] platform_load_wmask,
  output platform_load_rsp_valid,
  input platform_load_rsp_ready,
  output platform_load_rsp_error,
  output [31:0] platform_load_rsp_data,
`endif

    // This clock should comes from the crystal pad generated high speed clock (16MHz)
  input  hfextclk,
  output hfxoscen,// The signal to enable the crystal pad generated clock

  // This clock should comes from the crystal pad generated low speed clock (32.768KHz)
  input  lfextclk,
  output lfxoscen,// The signal to enable the crystal pad generated clock


  // The JTAG TCK is input, need to be pull-up
  input   io_pads_jtag_TCK_i_ival,

  // The JTAG TMS is input, need to be pull-up
  input   io_pads_jtag_TMS_i_ival,

  // The JTAG TDI is input, need to be pull-up
  input   io_pads_jtag_TDI_i_ival,

  // The JTAG TDO is output have enable
  output  io_pads_jtag_TDO_o_oval,
  output  io_pads_jtag_TDO_o_oe,

  // The GPIO are all bidir pad have enables
  input  [32-1:0] io_pads_gpioA_i_ival,
  output [32-1:0] io_pads_gpioA_o_oval,
  output [32-1:0] io_pads_gpioA_o_oe,

  input  [32-1:0] io_pads_gpioB_i_ival,
  output [32-1:0] io_pads_gpioB_o_oval,
  output [32-1:0] io_pads_gpioB_o_oe,

  //QSPI0 SCK and CS is output without enable
  output  io_pads_qspi0_sck_o_oval,
  output  io_pads_qspi0_cs_0_o_oval,

  //QSPI0 DQ is bidir I/O with enable, and need pull-up enable
  input   io_pads_qspi0_dq_0_i_ival,
  output  io_pads_qspi0_dq_0_o_oval,
  output  io_pads_qspi0_dq_0_o_oe,
  input   io_pads_qspi0_dq_1_i_ival,
  output  io_pads_qspi0_dq_1_o_oval,
  output  io_pads_qspi0_dq_1_o_oe,
  input   io_pads_qspi0_dq_2_i_ival,
  output  io_pads_qspi0_dq_2_o_oval,
  output  io_pads_qspi0_dq_2_o_oe,
  input   io_pads_qspi0_dq_3_i_ival,
  output  io_pads_qspi0_dq_3_o_oval,
  output  io_pads_qspi0_dq_3_o_oe,
  
  // Erst is input need to be pull-up by default
  input   io_pads_aon_erst_n_i_ival,

  // dbgmode are inputs need to be pull-up by default
  input  io_pads_dbgmode0_n_i_ival,
  input  io_pads_dbgmode1_n_i_ival,
  input  io_pads_dbgmode2_n_i_ival,

  // BootRom is input need to be pull-up by default
  input  io_pads_bootrom_n_i_ival,


  // dwakeup is input need to be pull-up by default
  input  io_pads_aon_pmu_dwakeup_n_i_ival,

      // PMU output is just output without enable
  output io_pads_aon_pmu_padrst_o_oval,
  output io_pads_aon_pmu_vddpaden_o_oval 
);


 
 wire sysper_icb_cmd_valid;
 wire sysper_icb_cmd_ready;

 wire sysfio_icb_cmd_valid;
 wire sysfio_icb_cmd_ready;

 wire sysmem_icb_cmd_valid;
 wire sysmem_icb_cmd_ready;
 wire sysmem_icb_cmd_read,sysmem_icb_rsp_valid,sysmem_icb_rsp_ready,sysmem_icb_rsp_err;
 wire [31:0] sysmem_icb_cmd_addr,sysmem_icb_cmd_wdata,sysmem_icb_rsp_rdata;
 wire [3:0] sysmem_icb_cmd_wmask;
 wire kwt_clk,kwt_rst_n;
`ifdef KWT_EXTERNAL_NICE
 wire kwt_req_valid,kwt_req_ready,kwt_rsp_valid,kwt_rsp_ready,kwt_rsp_error;
 wire [31:0] kwt_req_inst,kwt_req_rs1,kwt_req_rs2,kwt_rsp_data;
 wire dma_valid,dma_ready,dma_read,dma_rsp_valid,dma_rsp_ready,dma_rsp_error;
 wire [31:0] dma_addr,dma_wmask;
 wire [255:0] dma_wdata,dma_rsp_data;
 wire x_dma_valid,x_dma_ready,x_dma_rsp_valid,x_dma_rsp_ready,x_dma_rsp_error;
 wire [31:0] x_dma_addr;wire [255:0] x_dma_rsp_data;
`ifdef KWT_H16_SYSTEM
 kwt_ai_h16
`else
 kwt_nice_dma
`endif
 u_kwt_engine(.x_dma_valid(x_dma_valid),.x_dma_ready(x_dma_ready),.x_dma_addr(x_dma_addr),.x_dma_rsp_valid(x_dma_rsp_valid),.x_dma_rsp_ready(x_dma_rsp_ready),.x_dma_rsp_data(x_dma_rsp_data),.x_dma_rsp_error(x_dma_rsp_error),.clk(kwt_clk),.rst_n(kwt_rst_n),
   .nice_req_valid(kwt_req_valid),.nice_req_ready(kwt_req_ready),.nice_req_inst(kwt_req_inst),
   .nice_req_rs1(kwt_req_rs1),.nice_req_rs2(kwt_req_rs2),.nice_rsp_valid(kwt_rsp_valid),
   .nice_rsp_ready(kwt_rsp_ready),.nice_rsp_data(kwt_rsp_data),.nice_rsp_error(kwt_rsp_error),
   .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),
   .dma_wdata(dma_wdata),.dma_wmask(dma_wmask),.dma_rsp_valid(dma_rsp_valid),
   .dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
   .busy(),.done(),.error_code(),.task_tag(),.cycles());


 wire [2:0] sb_ext_cmd_valid,sb_ext_cmd_ready,sb_ext_cmd_read,sb_ext_rsp_valid,sb_ext_rsp_ready,sb_ext_rsp_err;
 wire [95:0] sb_ext_cmd_addr,sb_ext_cmd_wdata,sb_ext_rsp_rdata;wire [11:0] sb_ext_cmd_wmask;
 assign sb_ext_cmd_valid[2]=sysbus_load_valid;
 assign sysbus_load_ready=sb_ext_cmd_ready[2];
 assign sb_ext_cmd_read[2]=sysbus_load_read;
 assign sb_ext_cmd_addr[64+:32]=sysbus_load_addr;
 assign sb_ext_cmd_wdata[64+:32]=sysbus_load_wdata;
 assign sb_ext_cmd_wmask[8+:4]=sysbus_load_wmask;
 assign sysbus_load_rsp_valid=sb_ext_rsp_valid[2];
 assign sb_ext_rsp_ready[2]=sysbus_load_rsp_ready;
 assign sysbus_load_rsp_error=sb_ext_rsp_err[2];
 assign sysbus_load_rsp_data=sb_ext_rsp_rdata[64+:32];
 kwt_dma_sysbus32 u_dma_sysbus32(.clk(kwt_clk),.rst_n(kwt_rst_n),
 .req_valid(dma_valid),.req_ready(dma_ready),.req_read(dma_read),.req_addr(dma_addr),
 .req_wdata(dma_wdata),.req_wmask(dma_wmask),.rsp_valid(dma_rsp_valid),.rsp_ready(dma_rsp_ready),.rsp_data(dma_rsp_data),.rsp_error(dma_rsp_error),
 .icb_cmd_valid(sb_ext_cmd_valid[0]),.icb_cmd_ready(sb_ext_cmd_ready[0]),.icb_cmd_read(sb_ext_cmd_read[0]),
 .icb_cmd_addr(sb_ext_cmd_addr[0+:32]),.icb_cmd_wdata(sb_ext_cmd_wdata[0+:32]),.icb_cmd_wmask(sb_ext_cmd_wmask[0+:4]),
 .icb_rsp_valid(sb_ext_rsp_valid[0]),.icb_rsp_ready(sb_ext_rsp_ready[0]),.icb_rsp_rdata(sb_ext_rsp_rdata[0+:32]),.icb_rsp_err(sb_ext_rsp_err[0]));
 kwt_dma_sysbus32 u_x_dma_sysbus32(.clk(kwt_clk),.rst_n(kwt_rst_n),
 .req_valid(x_dma_valid),.req_ready(x_dma_ready),.req_read(1'b1),.req_addr(x_dma_addr),
 .req_wdata(256'b0),.req_wmask(32'b0),.rsp_valid(x_dma_rsp_valid),.rsp_ready(x_dma_rsp_ready),.rsp_data(x_dma_rsp_data),.rsp_error(x_dma_rsp_error),
 .icb_cmd_valid(sb_ext_cmd_valid[1]),.icb_cmd_ready(sb_ext_cmd_ready[1]),.icb_cmd_read(sb_ext_cmd_read[1]),
 .icb_cmd_addr(sb_ext_cmd_addr[32+:32]),.icb_cmd_wdata(sb_ext_cmd_wdata[32+:32]),.icb_cmd_wmask(sb_ext_cmd_wmask[4+:4]),
 .icb_rsp_valid(sb_ext_rsp_valid[1]),.icb_rsp_ready(sb_ext_rsp_ready[1]),.icb_rsp_rdata(sb_ext_rsp_rdata[32+:32]),.icb_rsp_err(sb_ext_rsp_err[1]));
 kwt_shared_sram32 u_kwt_shared(.clk(kwt_clk),.rst_n(kwt_rst_n),
 .cpu_valid(sysmem_icb_cmd_valid),.cpu_ready(sysmem_icb_cmd_ready),.cpu_read(sysmem_icb_cmd_read),
 .cpu_addr(sysmem_icb_cmd_addr),.cpu_wdata(sysmem_icb_cmd_wdata),.cpu_wmask(sysmem_icb_cmd_wmask),
 .cpu_rsp_valid(sysmem_icb_rsp_valid),.cpu_rsp_ready(sysmem_icb_rsp_ready),.cpu_rsp_data(sysmem_icb_rsp_rdata),.cpu_rsp_error(sysmem_icb_rsp_err));
`endif


 e203_subsys_top u_e203_subsys_top(
 .sb_ext_cmd_valid(sb_ext_cmd_valid),.sb_ext_cmd_ready(sb_ext_cmd_ready),
 .sb_ext_cmd_read(sb_ext_cmd_read),.sb_ext_cmd_addr(sb_ext_cmd_addr),
 .sb_ext_cmd_wdata(sb_ext_cmd_wdata),.sb_ext_cmd_wmask(sb_ext_cmd_wmask),
 .sb_ext_rsp_valid(sb_ext_rsp_valid),.sb_ext_rsp_ready(sb_ext_rsp_ready),
 .sb_ext_rsp_rdata(sb_ext_rsp_rdata),.sb_ext_rsp_err(sb_ext_rsp_err),

 .kwt_clk(kwt_clk),
 .kwt_rst_n(kwt_rst_n),
`ifdef KWT_EXTERNAL_NICE
 .kwt_req_valid(kwt_req_valid),
 .kwt_req_ready(kwt_req_ready),
 .kwt_req_inst(kwt_req_inst),
 .kwt_req_rs1(kwt_req_rs1),
 .kwt_req_rs2(kwt_req_rs2),
 .kwt_rsp_valid(kwt_rsp_valid),
 .kwt_rsp_ready(kwt_rsp_ready),
 .kwt_rsp_data(kwt_rsp_data),
 .kwt_rsp_error(kwt_rsp_error),
`endif

    .core_mhartid      (1'b0),
  



  `ifdef E203_HAS_ITCM_EXTITF //{
    .ext2itcm_icb_cmd_valid  (1'b0),
    .ext2itcm_icb_cmd_ready  (),
    .ext2itcm_icb_cmd_addr   (`E203_ITCM_ADDR_WIDTH'b0 ),
    .ext2itcm_icb_cmd_read   (1'b0 ),
    .ext2itcm_icb_cmd_wdata  (32'b0),
    .ext2itcm_icb_cmd_wmask  (4'b0),
    
    .ext2itcm_icb_rsp_valid  (),
    .ext2itcm_icb_rsp_ready  (1'b0),
    .ext2itcm_icb_rsp_err    (),
    .ext2itcm_icb_rsp_rdata  (),
  `endif//}

  `ifdef E203_HAS_DTCM_EXTITF //{
`ifdef KWT_PLATFORM_LOADER
    .ext2dtcm_icb_cmd_valid(platform_load_valid),
    .ext2dtcm_icb_cmd_ready(platform_load_ready),
    .ext2dtcm_icb_cmd_addr(platform_load_addr),
    .ext2dtcm_icb_cmd_read(platform_load_read),
    .ext2dtcm_icb_cmd_wdata(platform_load_wdata),
    .ext2dtcm_icb_cmd_wmask(platform_load_wmask),
    .ext2dtcm_icb_rsp_valid(platform_load_rsp_valid),
    .ext2dtcm_icb_rsp_ready(platform_load_rsp_ready),
    .ext2dtcm_icb_rsp_err(platform_load_rsp_error),
    .ext2dtcm_icb_rsp_rdata(platform_load_rsp_data),
`else
    .ext2dtcm_icb_cmd_valid  (1'b0),
    .ext2dtcm_icb_cmd_ready  (),
    .ext2dtcm_icb_cmd_addr   (`E203_DTCM_ADDR_WIDTH'b0 ),
    .ext2dtcm_icb_cmd_read   (1'b0 ),
    .ext2dtcm_icb_cmd_wdata  (32'b0),
    .ext2dtcm_icb_cmd_wmask  (4'b0),
    
    .ext2dtcm_icb_rsp_valid  (),
    .ext2dtcm_icb_rsp_ready  (1'b0),
    .ext2dtcm_icb_rsp_err    (),
    .ext2dtcm_icb_rsp_rdata  (),
`endif
  `endif//}

  .sysper_icb_cmd_valid (sysper_icb_cmd_valid),
  .sysper_icb_cmd_ready (sysper_icb_cmd_ready),
  .sysper_icb_cmd_read  (), 
  .sysper_icb_cmd_addr  (), 
  .sysper_icb_cmd_wdata (), 
  .sysper_icb_cmd_wmask (), 
  
  .sysper_icb_rsp_valid (sysper_icb_cmd_valid),
  .sysper_icb_rsp_ready (sysper_icb_cmd_ready),
  .sysper_icb_rsp_err   (1'b0  ),
  .sysper_icb_rsp_rdata (32'b0),


  .sysfio_icb_cmd_valid(sysfio_icb_cmd_valid),
  .sysfio_icb_cmd_ready(sysfio_icb_cmd_ready),
  .sysfio_icb_cmd_read (), 
  .sysfio_icb_cmd_addr (), 
  .sysfio_icb_cmd_wdata(), 
  .sysfio_icb_cmd_wmask(), 
   
  .sysfio_icb_rsp_valid(sysfio_icb_cmd_valid),
  .sysfio_icb_rsp_ready(sysfio_icb_cmd_ready),
  .sysfio_icb_rsp_err  (1'b0  ),
  .sysfio_icb_rsp_rdata(32'b0),

  .sysmem_icb_cmd_valid(sysmem_icb_cmd_valid),
  .sysmem_icb_cmd_ready(sysmem_icb_cmd_ready),
  .sysmem_icb_cmd_read(sysmem_icb_cmd_read), 
  .sysmem_icb_cmd_addr(sysmem_icb_cmd_addr), 
  .sysmem_icb_cmd_wdata(sysmem_icb_cmd_wdata), 
  .sysmem_icb_cmd_wmask(sysmem_icb_cmd_wmask), 

  .sysmem_icb_rsp_valid(sysmem_icb_rsp_valid),
  .sysmem_icb_rsp_ready(sysmem_icb_rsp_ready),
  .sysmem_icb_rsp_err(sysmem_icb_rsp_err),
  .sysmem_icb_rsp_rdata(sysmem_icb_rsp_rdata),

  .io_pads_jtag_TCK_i_ival    (io_pads_jtag_TCK_i_ival    ),
  .io_pads_jtag_TCK_o_oval    (),
  .io_pads_jtag_TCK_o_oe      (),
  .io_pads_jtag_TCK_o_ie      (),
  .io_pads_jtag_TCK_o_pue     (),
  .io_pads_jtag_TCK_o_ds      (),

  .io_pads_jtag_TMS_i_ival    (io_pads_jtag_TMS_i_ival    ),
  .io_pads_jtag_TMS_o_oval    (),
  .io_pads_jtag_TMS_o_oe      (),
  .io_pads_jtag_TMS_o_ie      (),
  .io_pads_jtag_TMS_o_pue     (),
  .io_pads_jtag_TMS_o_ds      (),

  .io_pads_jtag_TDI_i_ival    (io_pads_jtag_TDI_i_ival    ),
  .io_pads_jtag_TDI_o_oval    (),
  .io_pads_jtag_TDI_o_oe      (),
  .io_pads_jtag_TDI_o_ie      (),
  .io_pads_jtag_TDI_o_pue     (),
  .io_pads_jtag_TDI_o_ds      (),

  .io_pads_jtag_TDO_i_ival    (1'b1    ),
  .io_pads_jtag_TDO_o_oval    (io_pads_jtag_TDO_o_oval    ),
  .io_pads_jtag_TDO_o_oe      (io_pads_jtag_TDO_o_oe      ),
  .io_pads_jtag_TDO_o_ie      (),
  .io_pads_jtag_TDO_o_pue     (),
  .io_pads_jtag_TDO_o_ds      (),

  .io_pads_jtag_TRST_n_i_ival (1'b1 ),
  .io_pads_jtag_TRST_n_o_oval (),
  .io_pads_jtag_TRST_n_o_oe   (),
  .io_pads_jtag_TRST_n_o_ie   (),
  .io_pads_jtag_TRST_n_o_pue  (),
  .io_pads_jtag_TRST_n_o_ds   (),

  .test_mode(1'b0),
  .test_iso_override(1'b0),

  .io_pads_gpioA_i_ival       (io_pads_gpioA_i_ival),
  .io_pads_gpioA_o_oval       (io_pads_gpioA_o_oval),
  .io_pads_gpioA_o_oe         (io_pads_gpioA_o_oe), 

  .io_pads_gpioB_i_ival       (io_pads_gpioB_i_ival),
  .io_pads_gpioB_o_oval       (io_pads_gpioB_o_oval),
  .io_pads_gpioB_o_oe         (io_pads_gpioB_o_oe), 

  .io_pads_qspi0_sck_i_ival   (1'b1),
  .io_pads_qspi0_sck_o_oval   (io_pads_qspi0_sck_o_oval),
  .io_pads_qspi0_sck_o_oe     (),
  .io_pads_qspi0_dq_0_i_ival  (io_pads_qspi0_dq_0_i_ival),
  .io_pads_qspi0_dq_0_o_oval  (io_pads_qspi0_dq_0_o_oval),
  .io_pads_qspi0_dq_0_o_oe    (io_pads_qspi0_dq_0_o_oe),
  .io_pads_qspi0_dq_1_i_ival  (io_pads_qspi0_dq_1_i_ival),
  .io_pads_qspi0_dq_1_o_oval  (io_pads_qspi0_dq_1_o_oval),
  .io_pads_qspi0_dq_1_o_oe    (io_pads_qspi0_dq_1_o_oe),
  .io_pads_qspi0_dq_2_i_ival  (io_pads_qspi0_dq_2_i_ival),
  .io_pads_qspi0_dq_2_o_oval  (io_pads_qspi0_dq_2_o_oval),
  .io_pads_qspi0_dq_2_o_oe    (io_pads_qspi0_dq_2_o_oe),
  .io_pads_qspi0_dq_3_i_ival  (io_pads_qspi0_dq_3_i_ival),
  .io_pads_qspi0_dq_3_o_oval  (io_pads_qspi0_dq_3_o_oval),
  .io_pads_qspi0_dq_3_o_oe    (io_pads_qspi0_dq_3_o_oe),
  .io_pads_qspi0_cs_0_i_ival  (1'b1),
  .io_pads_qspi0_cs_0_o_oval  (io_pads_qspi0_cs_0_o_oval),
  .io_pads_qspi0_cs_0_o_oe    (), 

    .hfextclk        (hfextclk),
    .hfxoscen        (hfxoscen),
    .lfextclk        (lfextclk),
    .lfxoscen        (lfxoscen),

  .io_pads_aon_erst_n_i_ival        (io_pads_aon_erst_n_i_ival       ), 
  .io_pads_aon_erst_n_o_oval        (),
  .io_pads_aon_erst_n_o_oe          (),
  .io_pads_aon_erst_n_o_ie          (),
  .io_pads_aon_erst_n_o_pue         (),
  .io_pads_aon_erst_n_o_ds          (),
  .io_pads_aon_pmu_dwakeup_n_i_ival (io_pads_aon_pmu_dwakeup_n_i_ival),
  .io_pads_aon_pmu_dwakeup_n_o_oval (),
  .io_pads_aon_pmu_dwakeup_n_o_oe   (),
  .io_pads_aon_pmu_dwakeup_n_o_ie   (),
  .io_pads_aon_pmu_dwakeup_n_o_pue  (),
  .io_pads_aon_pmu_dwakeup_n_o_ds   (),
  .io_pads_aon_pmu_vddpaden_i_ival  (1'b1 ),
  .io_pads_aon_pmu_vddpaden_o_oval  (io_pads_aon_pmu_vddpaden_o_oval ),
  .io_pads_aon_pmu_vddpaden_o_oe    (),
  .io_pads_aon_pmu_vddpaden_o_ie    (),
  .io_pads_aon_pmu_vddpaden_o_pue   (),
  .io_pads_aon_pmu_vddpaden_o_ds    (),

  
    .io_pads_aon_pmu_padrst_i_ival    (1'b1 ),
    .io_pads_aon_pmu_padrst_o_oval    (io_pads_aon_pmu_padrst_o_oval ),
    .io_pads_aon_pmu_padrst_o_oe      (),
    .io_pads_aon_pmu_padrst_o_ie      (),
    .io_pads_aon_pmu_padrst_o_pue     (),
    .io_pads_aon_pmu_padrst_o_ds      (),

    .io_pads_bootrom_n_i_ival       (io_pads_bootrom_n_i_ival),
    .io_pads_bootrom_n_o_oval       (),
    .io_pads_bootrom_n_o_oe         (),
    .io_pads_bootrom_n_o_ie         (),
    .io_pads_bootrom_n_o_pue        (),
    .io_pads_bootrom_n_o_ds         (),

    .io_pads_dbgmode0_n_i_ival       (io_pads_dbgmode0_n_i_ival),

    .io_pads_dbgmode1_n_i_ival       (io_pads_dbgmode1_n_i_ival),

    .io_pads_dbgmode2_n_i_ival       (io_pads_dbgmode2_n_i_ival) 


  );


endmodule
