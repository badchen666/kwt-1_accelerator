// Derived platform: full 256 KiB TCM, byte-write mask, synchronous bank selection.
module sram_wrap_32KX64 #(parameter ADDRWIDTH=15, parameter DATAWIDTH=64)(
 input CLK, RSTN, input [ADDRWIDTH-1:0] ADDRESS, input CS, WE,
 input [7:0] WEM, input [DATAWIDTH-1:0] WDATA,
 output [DATAWIDTH-1:0] RDATA);
 localparam BANKS=1 << (ADDRWIDTH-12);
 wire [DATAWIDTH-1:0] q [0:BANKS-1];
 reg [ADDRWIDTH-12-1:0] selected;
 always @(posedge CLK or negedge RSTN)
   if (!RSTN) selected <= 0;
   else if (CS) selected <= ADDRESS[ADDRWIDTH-1:12];
 assign RDATA=q[selected];
 genvar b, k;
 generate for (b=0;b<BANKS;b=b+1) begin: banks
`ifdef FPGA
   reg [DATAWIDTH-1:0] mem[0:(1<<12)-1];
   reg [DATAWIDTH-1:0] rd;
   assign q[b]=rd;
   always @(posedge CLK) if (CS && ADDRESS[ADDRWIDTH-1:12]==b) begin
     if (!WE) rd <= mem[ADDRESS[11:0]];
     else for(integer j=0;j<8;j=j+1)
       if(WEM[j]) mem[ADDRESS[11:0]][j*8+:8] <= WDATA[j*8+:8];
   end
`else
   wire [DATAWIDTH-1:0] wen;
   for (k=0;k<DATAWIDTH;k=k+1) begin: mask
     assign wen[k]=!WEM[k/8];
   end
   RAMSP4KX64 ram(.Q(q[b]),.CLK(CLK),.CEN(!(CS && ADDRESS[ADDRWIDTH-1:12]==b)),
     .A(ADDRESS[11:0]),.D(WDATA),.GWEN(!WE),.WEN(wen),
     .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
`endif
 end endgenerate
endmodule
