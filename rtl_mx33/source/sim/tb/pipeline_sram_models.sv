`timescale 1ns/1ps
// Portable functional models, owned by this project. Simulation only.
// DC must link the original foundry Liberty/DB cells, not this file.
`ifdef SYNTHESIS
    PORTABLE_SRAM_MODELS_MUST_NOT_BE_SYNTHESIZED invalid_use();
`endif
`define PIPELINE_SP_MODEL(NAME,AW,DEPTH) \
module NAME(input wire CLK,CEN,GWEN,input wire [15:0] WEN,input wire [AW-1:0] A,input wire [15:0] D,output reg [15:0] Q,input wire [2:0] EMA,input wire [1:0] EMAW,input wire RET1N); \
    reg [15:0] memory[0:DEPTH-1];integer bit_index; \
    always @(posedge CLK)if(!CEN)begin \
        if(!GWEN)begin for(bit_index=0;bit_index<16;bit_index=bit_index+1)if(!WEN[bit_index])memory[A][bit_index]<=D[bit_index];Q<=16'hxxxx;end \
        else Q<=memory[A]; \
    end \
endmodule
`define PIPELINE_TP_MODEL(NAME,AW,DEPTH) \
module NAME(output reg [15:0] QA,input wire CLKA,CENA,input wire [AW-1:0] AA,input wire CLKB,CENB,input wire [15:0] WENB,input wire [AW-1:0] AB,input wire [15:0] DB,input wire [2:0] EMAA,EMAB,input wire RET1N,COLLDISN); \
    reg [15:0] memory[0:DEPTH-1];integer bit_index; \
    always @(posedge CLKA)if(!CENA)QA<=memory[AA]; \
    always @(posedge CLKB)if(!CENB)begin for(bit_index=0;bit_index<16;bit_index=bit_index+1)if(!WENB[bit_index])memory[AB][bit_index]<=DB[bit_index];end \
endmodule
`PIPELINE_SP_MODEL(RAMSP128X16,7,128)
`PIPELINE_SP_MODEL(RAMSP1024X16,10,1024)
`PIPELINE_TP_MODEL(RAMTP128X16,7,128)
`PIPELINE_TP_MODEL(RAMTP1024X16,10,1024)
`undef PIPELINE_SP_MODEL
`undef PIPELINE_TP_MODEL
