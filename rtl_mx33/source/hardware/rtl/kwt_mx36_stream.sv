// 36-byte wire block: 32 FP8 element bytes, 1 scale byte, 3 zero padding bytes.
// Finite 64-byte carry arrays; word-aligned streams continue across row boundaries.
module kwt_mx36_unpack(
 input clk,rst_n,start_valid,output start_ready,input [15:0] start_blocks,input [4:0] start_skip,
 input s_valid,output s_ready,input [255:0] s_data,
 output m_valid,input m_ready,output [263:0] m_data,output m_last,m_error,
 output reg busy,output reg done,output reg error
);
 reg [511:0] carry;
 reg [6:0] bytes;
 reg [15:0] left;
 reg [21:0] beats;
 reg [4:0] skip;
 wire pop=m_valid && m_ready;
 wire push=s_valid && s_ready;
 wire [6:0] remaining_bytes=bytes-(pop?36:0);
 wire [6:0] incoming=32-{2'b0,skip};
 wire [511:0] after_pop=pop?carry>>288:carry;
 assign start_ready=!busy;
 assign s_ready=busy && beats!=0 && remaining_bytes+incoming<=64;
 assign m_valid=busy && left!=0 && bytes>=36;
 assign m_data=carry[263:0];
 assign m_error=|carry[287:264];
 assign m_last=left==1;
 always @(posedge clk)begin
  if(!rst_n)begin busy<=0;done<=0;error<=0;carry<=0;bytes<=0;left<=0;beats<=0;skip<=0;end
  else begin
   done<=0;
   if(start_valid && start_ready)begin
    carry<=0;bytes<=0;left<=start_blocks;skip<=start_skip;
    beats<=({6'b0,start_blocks}*36+start_skip+31)>>5;
    busy<=start_blocks!=0 && start_skip[1:0]==0;
    error<=start_blocks==0 || start_skip[1:0]!=0;
    done<=start_blocks==0 || start_skip[1:0]!=0;
   end else if(busy)begin
    if(pop)begin left<=left-1'b1;if(m_error)error<=1;end
    if(push)begin
     carry<=after_pop | (({256'b0,s_data} >> (skip*8)) << (remaining_bytes*8));
     bytes<=remaining_bytes+incoming;skip<=0;beats<=beats-1'b1;
    end else if(pop)begin carry<=after_pop;bytes<=remaining_bytes;end
    if(pop && m_last)begin busy<=0;done<=1;bytes<=0;carry<=0;end
   end
  end
 end
endmodule

module kwt_mx36_pack(
 input clk,rst_n,start_valid,output start_ready,input [15:0] start_blocks,
 input s_valid,output s_ready,input [263:0] s_data,
 output m_valid,input m_ready,output [255:0] m_data,output [31:0] m_mask,output m_last,
 output reg busy,output reg done,output reg error
);
 reg [511:0] carry;
 reg [6:0] bytes;
 reg [15:0] left;
 reg [21:0] beats;
 wire pop=m_valid && m_ready;
 wire push=s_valid && s_ready;
 wire [6:0] consumed=bytes>=32?32:bytes;
 wire [6:0] remaining_bytes=bytes-(pop?consumed:0);
 wire [511:0] after_pop=pop?carry>>(consumed*8):carry;
 assign start_ready=!busy;
 assign s_ready=busy && left!=0 && remaining_bytes<=28;
 assign m_valid=busy && (bytes>=32 || (left==0 && bytes!=0));
 assign m_data=carry[255:0];
 assign m_mask=bytes>=32?32'hffffffff:(32'hffffffff >> (32-bytes));
 assign m_last=beats==1;
 always @(posedge clk)begin
  if(!rst_n)begin busy<=0;done<=0;error<=0;carry<=0;bytes<=0;left<=0;beats<=0;end
  else begin
   done<=0;
   if(start_valid && start_ready)begin
    carry<=0;bytes<=0;left<=start_blocks;beats<=({6'b0,start_blocks}*36+31)>>5;
    busy<=start_blocks!=0;error<=start_blocks==0;done<=start_blocks==0;
   end else if(busy)begin
    if(push)begin
     carry<=after_pop | ({248'b0,s_data} << (remaining_bytes*8));
     bytes<=remaining_bytes+36;left<=left-1'b1;
    end else if(pop)begin carry<=after_pop;bytes<=remaining_bytes;end
    if(pop)beats<=beats-1'b1;
    if(pop && m_last)begin busy<=0;done<=1;bytes<=0;carry<=0;end
   end
  end
 end
endmodule

// Hold the wide response credit until all eight scalar writes have handshaken.
// This adapter adds a word index, not another wide FIFO or an imaginary 8-write port.
module kwt_dma_words(
 input clk,rst_n,input s_valid,output s_ready,input [255:0] s_data,
 output m_valid,input m_ready,output [31:0] m_data,output [2:0] m_index
);
 reg [2:0] index;
 assign m_valid=s_valid;
 assign m_data=s_data[index*32+:32];
 assign m_index=index;
 assign s_ready=m_ready && index==7;
 always @(posedge clk)if(!rst_n)index<=0;
 else if(m_valid && m_ready)index<=index+1'b1;
endmodule

// Each wire group has one 32-byte scale line followed by 32 code lines.
// The response buffer holds a complete reconstructed block under backpressure.
// Scale banks are filled before their first use in each group.
module kwt_mx33_weight_unpack #(parameter DUAL_SCALE_BANK=0)(
 input clk,rst_n,
 input s_valid,output s_ready,input [255:0] s_data,
 input s_is_scale,input scale_bank,input [4:0] scale_index,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg done
);
 reg [255:0] scale_primary;
 wire [7:0] primary_byte=scale_primary[scale_index*8+:8];
 wire [7:0] scale_byte;
 wire accept_data=!m_valid || m_ready;
 reg last;
 assign s_ready=s_is_scale || accept_data;
 always @(posedge clk)
  if(rst_n && s_valid && s_is_scale && (!DUAL_SCALE_BANK || !scale_bank))
   scale_primary<=s_data;
 generate if(DUAL_SCALE_BANK)begin: alternate
  reg [255:0] scale_secondary;
  always @(posedge clk)
   if(rst_n && s_valid && s_is_scale && scale_bank)
    scale_secondary<=s_data;
  assign scale_byte=scale_bank?scale_secondary[scale_index*8+:8]:primary_byte;
 end else begin: single
  assign scale_byte=primary_byte;
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)begin
   m_valid<=0;
   done<=0;
  end else begin
   done<=m_valid && m_ready && last;
   if(accept_data)begin
    m_valid<=s_valid && !s_is_scale;
    if(s_valid && !s_is_scale)begin
     m_data<={scale_byte,s_data};
     last<=s_last;
    end
   end
  end
 end
endmodule
