// 512 KiB platform array; all arbitration/response logic belongs to AI Engine area.
// DMA: one 32-byte beat per cycle, eight TOTAL credits, ordered retirement.
// CPU: one independent 32-bit transaction. Single-port banks arbitrate fairly.
module kwt_shared_sram(
 input clk,rst_n,
 input cpu_valid, output cpu_ready, input cpu_read,
 input [31:0] cpu_addr,cpu_wdata, input [3:0] cpu_wmask,
 output cpu_rsp_valid, input cpu_rsp_ready,
 output reg [31:0] cpu_rsp_data, output reg cpu_rsp_error,
 input dma_valid, output dma_ready, input dma_read,
 input [31:0] dma_addr, input [255:0] dma_wdata, input [31:0] dma_wmask,
 output dma_rsp_valid, input dma_rsp_ready,
 output [255:0] dma_rsp_data, output dma_rsp_error,
 output [3:0] dma_outstanding
);
`ifdef KWT_BCR2_S
 localparam BANK_COUNT=7,BANK_WIDTH=3;
 wire cpu_legal=cpu_addr[31:19]==13'h1400 && cpu_addr[1:0]==0 &&
                (cpu_addr[18:17]!=0 || cpu_addr[16:14]==0);
 wire dma_legal=dma_addr[31:19]==13'h1400 && dma_addr[4:0]==0 &&
                (dma_addr[18:17]!=0 || dma_addr[16:14]==0);
 wire [2:0] cb=cpu_addr[18:17]==0 ? {1'b0,cpu_addr[6:5]} : 3'd3+{1'b0,cpu_addr[18:17]};
 wire [2:0] db=dma_addr[18:17]==0 ? {1'b0,dma_addr[6:5]} : 3'd3+{1'b0,dma_addr[18:17]};
`else
 localparam BANK_COUNT=4,BANK_WIDTH=2;
 wire cpu_legal=cpu_addr[31:19]==13'h1400 && cpu_addr[1:0]==0;
 wire dma_legal=dma_addr[31:19]==13'h1400 && dma_addr[4:0]==0;
 wire [1:0] cb=cpu_addr[6:5], db=dma_addr[6:5];
`endif
 reg [3:0] used;
 reg [2:0] head,tail;
 reg [7:0] returned;
 reg [255:0] response_data[0:7];
 reg [7:0] response_error;
 reg cpu_pending,cpu_returned;
 reg [BANK_COUNT-1:0] favor_cpu;
 wire cwant=cpu_valid && !cpu_pending;
 wire dwant=dma_valid && used<8;
 wire collision=cwant && dwant && cpu_legal && dma_legal && cb==db;
 assign cpu_ready=!cpu_pending && (!collision || favor_cpu[cb]);
 assign dma_ready=used<8 && (!collision || !favor_cpu[db]);
 wire cfire=cpu_valid && cpu_ready, dfire=dma_valid && dma_ready;
 wire dpop=dma_rsp_valid && dma_rsp_ready;
 assign dma_outstanding=used;
 assign dma_rsp_valid=used!=0 && returned[head];
 assign dma_rsp_data=response_data[head];
 assign dma_rsp_error=response_error[head];
 assign cpu_rsp_valid=cpu_pending && cpu_returned;
 wire [255:0] q[0:BANK_COUNT-1];
`ifdef KWT_BCR2_S
 // Four interleaved 4-KiB parameter banks; three 128-KiB non-parameter
 // regions. All new small macros remain platform storage in AI-v2 accounting.
 genvar b,l;
 generate for(b=0;b<7;b=b+1)begin: region_banks
  wire cg=cfire && cpu_legal && cb==b;
  wire dg=dfire && dma_legal && db==b;
  wire select=cg || dg;
  wire read=dg?dma_read:cpu_read;
  wire [255:0] data=dg?dma_wdata:({224'b0,cpu_wdata} << (cpu_addr[4:2]*32));
  wire [31:0] bytes=dg?dma_wmask:({28'b0,cpu_wmask} << (cpu_addr[4:2]*4));
  if(b<4)begin: parameters
   wire [6:0] address=dg?dma_addr[13:7]:cpu_addr[13:7];
   for(l=0;l<16;l=l+1)begin: lanes
    wire [15:0] mask;
    for(genvar k=0;k<16;k=k+1)begin: mask_bits
     assign mask[k]=!bytes[l*2+k/8];
    end
    RAMSP128X16 ram(.Q(q[b][l*16+:16]),.CLK(clk),.CEN(!select),
      .A(address),.D(data[l*16+:16]),.GWEN(read),.WEN(mask),
      .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
   end
  end else begin: nonparameters
   wire [11:0] address=dg?dma_addr[16:5]:cpu_addr[16:5];
   for(l=0;l<4;l=l+1)begin: lanes
    wire [63:0] mask;
    for(genvar k=0;k<64;k=k+1)begin: mask_bits
     assign mask[k]=!bytes[l*8+k/8];
    end
    RAMSP4KX64 ram(.Q(q[b][l*64+:64]),.CLK(clk),.CEN(!select),
      .A(address),.D(data[l*64+:64]),.GWEN(read),.WEN(mask),
      .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
   end
  end
 end endgenerate
`else
 genvar b,l;
 generate for(b=0;b<4;b=b+1)begin: banks
  wire cg=cfire && cpu_legal && cb==b;
  wire dg=dfire && dma_legal && db==b;
  wire select=cg || dg;
  wire read=dg?dma_read:cpu_read;
  wire [11:0] address=dg?dma_addr[18:7]:cpu_addr[18:7];
  wire [255:0] data=dg?dma_wdata:({224'b0,cpu_wdata} << (cpu_addr[4:2]*32));
  wire [31:0] bytes=dg?dma_wmask:({28'b0,cpu_wmask} << (cpu_addr[4:2]*4));
  for(l=0;l<4;l=l+1)begin: lanes
   wire [63:0] mask;
   for(genvar k=0;k<64;k=k+1)begin: mask_bits
    assign mask[k]=!bytes[l*8+k/8];
   end
   RAMSP4KX64 ram(.Q(q[b][l*64+:64]),.CLK(clk),.CEN(!select),
     .A(address),.D(data[l*64+:64]),.GWEN(read),.WEN(mask),
     .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
  end
 end endgenerate
`endif
 // A synchronous macro result is captured on the cycle following its access.
 reg dpipe,cpipe,dp_read,dp_error,cp_read,cp_error;
 reg [BANK_WIDTH-1:0] dp_bank,cp_bank;
 reg [2:0] dp_slot,cp_word;
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin
   used<=0;head<=0;tail<=0;returned<=0;response_error<=0;
   cpu_pending<=0;cpu_returned<=0;cpu_rsp_data<=0;cpu_rsp_error<=0;
   dpipe<=0;cpipe<=0;favor_cpu<={BANK_COUNT{1'b1}};
  end else begin
   case({dfire,dpop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(dpop)begin returned[head]<=0;head<=head+1'b1;end
   if(dfire)begin tail<=tail+1'b1;returned[tail]<=0;end
   if(cpu_rsp_valid && cpu_rsp_ready)begin cpu_pending<=0;cpu_returned<=0;end
   if(cfire)begin cpu_pending<=1;cpu_returned<=0;end
   if(collision && (cfire || dfire)) favor_cpu[cb]<=!cfire;
   dpipe<=dfire;cpipe<=cfire;
   if(dfire)begin dp_read<=dma_read;dp_error<=!dma_legal;dp_bank<=db;dp_slot<=tail;end
   if(cfire)begin cp_read<=cpu_read;cp_error<=!cpu_legal;cp_bank<=cb;cp_word<=cpu_addr[4:2];end
   if(dpipe)begin
    response_data[dp_slot]<=dp_read && !dp_error?q[dp_bank]:256'b0;
    response_error[dp_slot]<=dp_error;
    returned[dp_slot]<=1;
   end
   if(cpipe)begin
    cpu_rsp_data<=cp_read && !cp_error?(q[cp_bank] >> (cp_word*32)):32'b0;
    cpu_rsp_error<=cp_error;cpu_returned<=1;
   end
  end
 end
endmodule
