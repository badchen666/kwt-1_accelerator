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
 wire [2:0] sb_ext_cmd_valid,sb_ext_cmd_ready,sb_ext_cmd_read,sb_ext_rsp_valid,sb_ext_rsp_ready,sb_ext_rsp_err;
 wire [95:0] sb_ext_cmd_addr,sb_ext_cmd_wdata,sb_ext_rsp_rdata;
 wire [11:0] sb_ext_cmd_wmask;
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

 assign sb_ext_cmd_valid[1]=1'b0;
 assign sb_ext_cmd_read[1]=1'b0;
 assign sb_ext_cmd_addr[32+:32]=32'd0;
 assign sb_ext_cmd_wdata[32+:32]=32'd0;
 assign sb_ext_cmd_wmask[4+:4]=4'd0;
 assign sb_ext_rsp_ready[1]=1'b1;

 k64_nice_bridge u_k64_bridge(
  .clk(kwt_clk),.rst_n(kwt_rst_n),
  .req_valid(kwt_req_valid),.req_ready(kwt_req_ready),.req_inst(kwt_req_inst),
  .req_rs1(kwt_req_rs1),.req_rs2(kwt_req_rs2),.rsp_valid(kwt_rsp_valid),
  .rsp_ready(kwt_rsp_ready),.rsp_data(kwt_rsp_data),.rsp_error(kwt_rsp_error),
  .commit_write(sysmem_icb_cmd_valid && sysmem_icb_cmd_ready && !sysmem_icb_cmd_read),
  .commit_address(sysmem_icb_cmd_addr),.commit_data(sysmem_icb_cmd_wdata),.commit_mask(sysmem_icb_cmd_wmask),
  .dma_cmd_valid(sb_ext_cmd_valid[0]),.dma_cmd_ready(sb_ext_cmd_ready[0]),.dma_cmd_read(sb_ext_cmd_read[0]),
  .dma_cmd_addr(sb_ext_cmd_addr[0+:32]),.dma_cmd_wdata(sb_ext_cmd_wdata[0+:32]),.dma_cmd_wmask(sb_ext_cmd_wmask[0+:4]),
  .dma_rsp_valid(sb_ext_rsp_valid[0]),.dma_rsp_ready(sb_ext_rsp_ready[0]),.dma_rsp_rdata(sb_ext_rsp_rdata[0+:32]),
  .dma_rsp_err(sb_ext_rsp_err[0]));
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

// Watch the native single-outstanding shared SRAM port. A store enters the
// mirror only when its successful response is accepted.
module mx33_directory_mirror(
    input wire clk, rst_n,
    input wire command_fire, command_read,
    input wire [31:0] command_address, command_data,
    input wire [3:0] command_mask,
    input wire response_fire, response_error,
    input wire [31:0] response_data,
    output reg [159:0] snapshot,
    output reg snapshot_valid
);
    wire directory_address = command_address[31:5]==27'h5003f80 && command_address[1:0]==0;
    wire [2:0] command_word = command_address[4:2];
    reg pending_write;
    reg [2:0] pending_word;
    reg [31:0] pending_data;
    reg [3:0] pending_mask;
    reg [15:0] init_bytes;
    reg [3:0] epoch_bytes;
    wire commit = pending_write && response_fire && !response_error;
    wire [31:0] prior_word = snapshot[pending_word*32+:32];
    wire [31:0] expanded_mask;
    wire [3:0] clear_bytes;
    for(genvar b=0;b<4;b=b+1)begin : byte_lanes
        assign expanded_mask[b*8+:8] = {8{pending_mask[b]}};
        assign clear_bytes[b] = pending_mask[b] && pending_data[b*8+:8]==0;
    end
    wire [31:0] merged_word = (prior_word & ~expanded_mask) | (pending_data & expanded_mask);
    wire start_init = snapshot_valid && pending_word==1 &&
                      ((prior_word[11:0] & ~merged_word[11:0])!=0 ||
                       (&pending_mask[1:0] && merged_word[11:0]==0));

    always @(posedge clk) begin
        if(!rst_n) begin
            pending_write<=0;
            pending_word<=0;
            pending_data<=0;
            pending_mask<=0;
            snapshot<=0;
            snapshot_valid<=0;
            init_bytes<=0;
            epoch_bytes<=0;
        end else begin
            if(response_fire)pending_write<=0;
            if(command_fire)begin
                pending_write<=!command_read && directory_address && command_word<5 && |command_mask;
                if(!command_read && directory_address && command_word<5 && |command_mask)begin
                    pending_word<=command_word;
                    pending_data<=command_data;
                    pending_mask<=command_mask;
                end
            end
            if(commit)begin
                snapshot[pending_word*32+:32]<=merged_word;
                if(start_init)begin
                    snapshot_valid<=0;
                    init_bytes<={12'b0,clear_bytes};
                    epoch_bytes<=0;
                end else if(!snapshot_valid && pending_word!=0)begin
                    init_bytes[(pending_word-1)*4+:4]<=
                        (init_bytes[(pending_word-1)*4+:4] & ~pending_mask) | clear_bytes;
                end else if(!snapshot_valid && (&init_bytes))begin
                    epoch_bytes<=epoch_bytes | pending_mask;
                    if((&(epoch_bytes | pending_mask)) && merged_word[31:16]==0 && merged_word[15:0]!=0)begin
                        snapshot_valid<=1;
                        init_bytes<=0;
                        epoch_bytes<=0;
                    end
                end else if(snapshot_valid && pending_word==0 && merged_word!=prior_word)begin
                    snapshot_valid<=0;
                    init_bytes<=0;
                    epoch_bytes<=0;
                end
            end
        end
    end

`ifndef SYNTHESIS
    // At a read command, include a simultaneous commit from the previous
    // write. Check only bytes known since reset. A poll burst can straddle
    // writes, so compare each accepted native response at its own edge.
    reg [19:0] known;
    reg read_pending;
    reg [31:0] expected;
    reg [3:0] expected_mask;
    integer commits=0, read_words=0, checked_bytes=0, epochs=0;
    reg previously_valid;
    always @(posedge clk)begin
        if(!rst_n)begin
            known<=0;
            read_pending<=0;
            previously_valid<=0;
        end else begin
            previously_valid<=snapshot_valid;
            if(snapshot_valid && !previously_valid)epochs++;
            if(commit)begin
                known[pending_word*4+:4]<=known[pending_word*4+:4] | pending_mask;
                commits++;
            end
            if(response_fire)begin
                read_pending<=0;
                if(read_pending && !response_error)begin
                    read_words++;
                    for(integer b=0;b<4;b=b+1)if(expected_mask[b])begin
                        if(response_data[b*8+:8]!==expected[b*8+:8])
                            $fatal(1,"Committed directory byte differs from the shared SRAM response");
                        checked_bytes++;
                    end
                end
            end
            if(command_fire)begin
                if(pending_write && !response_fire)$fatal(1,"Directory write response was lost");
                read_pending<=command_read && directory_address;
                if(command_read && directory_address)begin
                    expected_mask<=0;
                    expected<=0;
                    if(command_word<5)begin
                        expected<=commit && pending_word==command_word ? merged_word : snapshot[command_word*32+:32];
                        expected_mask<=known[command_word*4+:4] |
                                       (commit && pending_word==command_word ? pending_mask : 4'b0);
                    end
                end
            end
        end
    end
    final $display("MX33_DIRECTORY commits=%0d reads=%0d checked_bytes=%0d epochs=%0d",
                   commits,read_words,checked_bytes,epochs);
`endif
endmodule

module mx33_directory_native_port(
    input wire clk, rst_n,
    input wire command_valid, command_ready, command_read,
    input wire [31:0] command_address, command_data,
    input wire [3:0] command_mask,
    input wire response_valid, response_ready, response_error,
    input wire [31:0] response_data,
    output wire [159:0] snapshot,
    output wire snapshot_valid
);
    mx33_directory_mirror committed(
        .clk(clk),.rst_n(rst_n),.command_fire(command_valid && command_ready),
        .command_read(command_read),.command_address(command_address),.command_data(command_data),
        .command_mask(command_mask),.response_fire(response_valid && response_ready),
        .response_error(response_error),.response_data(response_data),
        .snapshot(snapshot),.snapshot_valid(snapshot_valid));
endmodule
