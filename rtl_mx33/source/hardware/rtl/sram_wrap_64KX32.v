// Derived platform: full 256 KiB TCM, byte-write mask, synchronous bank selection.
module sram_wrap_64KX32 #(parameter ADDRWIDTH=16, parameter DATAWIDTH=32)(
 input CLK, RSTN, input [ADDRWIDTH-1:0] ADDRESS, input CS, WE,
 input [3:0] WEM, input [DATAWIDTH-1:0] WDATA,
 output [DATAWIDTH-1:0] RDATA);
`ifdef KWT_I2_DTCM_SPARSE
 // One rounded 32-KiB macro for the legal 16-KiB parameter window, plus
 // four macros retaining the original upper 128-KiB non-parameter region.
 localparam BANKS=5;
 wire legal=ADDRESS<16'h4000 || (ADDRESS>=16'h8000 && ADDRESS<16'hc000) || ADDRESS>=16'hfffc;
 wire [2:0] requested_bank=ADDRESS<16'h4000 ? ADDRESS[15:13] : ADDRESS<16'hc000 ? ADDRESS[15:13]-3'd2 : 3'd4;
`else
 localparam BANKS=1 << (ADDRWIDTH-13);
 wire legal=1'b1;
 wire [ADDRWIDTH-13-1:0] requested_bank=ADDRESS[ADDRWIDTH-1:13];
`endif
 wire [DATAWIDTH-1:0] q [0:BANKS-1];
 reg [ADDRWIDTH-13-1:0] selected;
 always @(posedge CLK or negedge RSTN)
   if (!RSTN) selected <= 0;
   else if (CS && legal) selected <= requested_bank;
 assign RDATA=q[selected];
 genvar b, k;
 generate for (b=0;b<BANKS;b=b+1) begin: banks
`ifdef FPGA
   reg [DATAWIDTH-1:0] mem[0:(1<<13)-1];
   reg [DATAWIDTH-1:0] rd;
   assign q[b]=rd;
   always @(posedge CLK) if (CS && legal && requested_bank==b) begin
     if (!WE) rd <= mem[ADDRESS[12:0]];
     else for(integer j=0;j<4;j=j+1)
       if(WEM[j]) mem[ADDRESS[12:0]][j*8+:8] <= WDATA[j*8+:8];
   end
`else
   wire [DATAWIDTH-1:0] wen;
   for (k=0;k<DATAWIDTH;k=k+1) begin: mask
     assign wen[k]=!WEM[k/8];
   end
   if(b<4)begin: full_source_and_activation
   RAMSP8KX32 ram(.Q(q[b]),.CLK(CLK),.CEN(!(CS && legal && requested_bank==b)),
     .A(ADDRESS[12:0]),.D(WDATA),.GWEN(!WE),.WEN(wen),
     .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
   end else begin: actual_small_control
    pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(4),.DUAL_PORT(0)) ram(
     .clk(CLK),.read_en(CS && legal && requested_bank==b && !WE),.read_address(ADDRESS[1:0]),.read_data(q[b]),
     .write_en(CS && legal && requested_bank==b && WE),.write_address(ADDRESS[1:0]),.write_data(WDATA),
     .write_mask({{8{WEM[3]}},{8{WEM[2]}},{8{WEM[1]}},{8{WEM[0]}}}));
   end
`endif
 end endgenerate
endmodule
