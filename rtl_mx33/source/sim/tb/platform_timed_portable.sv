`timescale 1ns/1ps
// Legal-operation portable platform binding. Native ARM_UD_MODEL specifies
// 0.010 ns sequential plus 0.001 ns output buffer propagation. Preserve that
// event separation when the E203 instruction path generates gated clocks.
// Native four-state/retention/timing checks remain separate Icarus evidence.
`ifdef SYNTHESIS
 PORTABLE_PLATFORM_MEMORY_MUST_NOT_BE_SYNTHESIZED invalid_use();
`endif
module RAMSP4KX64(output reg [63:0] Q,input CLK,CEN,input [63:0] WEN,
 input [11:0] A,input [63:0] D,input [2:0] EMA,input [1:0] EMAW,input GWEN,RET1N);
 reg [63:0] memory[0:4095];
 always @(posedge CLK)if(!CEN && RET1N)begin
  if(!GWEN)begin for(integer b=0;b<64;b=b+1)if(!WEN[b])memory[A][b]<=D[b];end
  else Q<=#0.011 memory[A];
 end
endmodule
module RAMSP8KX32(output reg [31:0] Q,input CLK,CEN,input [31:0] WEN,
 input [12:0] A,input [31:0] D,input [2:0] EMA,input [1:0] EMAW,input GWEN,RET1N);
 reg [31:0] memory[0:8191];
 always @(posedge CLK)if(!CEN && RET1N)begin
  if(!GWEN)begin for(integer b=0;b<32;b=b+1)if(!WEN[b])memory[A][b]<=D[b];end
  else Q<=#0.011 memory[A];
 end
endmodule
module ROM1KX32(output CENY,output [9:0] AY,output reg [31:0] Q,
 input CLK,CEN,input [9:0] A,input [2:0] EMA,input TEN,BEN,TCEN,input [9:0] TA,input [31:0] TQ,input PGEN,KEN);
 reg [31:0] memory[0:1023];initial $readmemb("ROM1KX32_verilog.rcf",memory);
 assign CENY=CEN;assign AY=A;
 always @(posedge CLK)if(!CEN)Q<=#0.011 memory[A];
endmodule
