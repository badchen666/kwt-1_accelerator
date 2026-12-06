package r3_memory_observation;
 bit observe=0,close_window=0;
endpackage
`timescale 1ns/1ps
// Physical SMIC40 SRAM adapter. Every enabled read has one clock of latency.
// DUAL_PORT=1 uses the foundry 1R1W RAMTP family; DUAL_PORT=0 uses RAMSP.
// No storage reset. Validity, ownership and reset cancellation belong to users.
module pipeline_sram_1r1w #(
    parameter WIDTH=32,DEPTH=128,ADDR_W=(DEPTH<=1 ? 1 : $clog2(DEPTH)),DUAL_PORT=1
)(
    input wire clk,read_en,input wire [ADDR_W-1:0] read_address,
    output wire [WIDTH-1:0] read_data,
    input wire write_en,input wire [ADDR_W-1:0] write_address,
    input wire [WIDTH-1:0] write_data,write_mask
);
    localparam LARGE=DEPTH>256;
    localparam MACRO_DEPTH=LARGE ? 1024 : 128;
    localparam MACRO_AW=LARGE ? 10 : 7;
    localparam BANKS=(DEPTH+MACRO_DEPTH-1)/MACRO_DEPTH;
    localparam BANK_W=BANKS<=1 ? 1 : $clog2(BANKS);
    localparam LANES=(WIDTH+15)/16;
    // The 1R1W library has cross-port clock checks. Stage write transactions
    // on the rising edge and commit them on the falling edge; reads remain
    // rising-edge synchronous. Data written this cycle is available to the
    // next cycle's read. The generated inverted clock is constrained in DC.
    wire macro_write_en;
    wire [ADDR_W-1:0] macro_write_address;
    wire [WIDTH-1:0] macro_write_data,macro_write_mask;
    generate if(DUAL_PORT)begin:write_stage
        reg enabled=1'b0;
        reg [ADDR_W-1:0] address;
        reg [WIDTH-1:0] data,mask;
        always @(posedge clk)begin
            enabled<=write_en;
            if(write_en)begin
                address<=write_address;data<=write_data;mask<=write_mask;
            end
        end
        assign macro_write_en=enabled;
        assign macro_write_address=address;
        assign macro_write_data=data;
        assign macro_write_mask=mask;
    end else begin:direct_write
        assign macro_write_en=write_en;
        assign macro_write_address=write_address;
        assign macro_write_data=write_data;
        assign macro_write_mask=write_mask;
    end endgenerate
    wire write_clock=~clk;
    wire [LANES*16-1:0] padded_data={{(LANES*16-WIDTH){1'b0}},macro_write_data};
    wire [LANES*16-1:0] padded_mask={{(LANES*16-WIDTH){1'b0}},macro_write_mask};
    wire [LANES*16-1:0] bank_data[0:BANKS-1];
    reg [BANK_W-1:0] read_bank;
    always @(posedge clk)if(read_en)read_bank<=read_address/MACRO_DEPTH;
    assign read_data=bank_data[read_bank][WIDTH-1:0];
    genvar bank,lane;
    generate for(bank=0;bank<BANKS;bank=bank+1)begin:banks
        wire rd=read_en && read_address/MACRO_DEPTH==bank;
        wire wr=macro_write_en && macro_write_address/MACRO_DEPTH==bank;
        wire [MACRO_AW-1:0] ra=read_address;
        wire [MACRO_AW-1:0] wa=macro_write_address;
        for(lane=0;lane<LANES;lane=lane+1)begin:lanes
            wire [15:0] wen=~padded_mask[lane*16+:16];
            if(DUAL_PORT)begin:dp
                if(LARGE)begin:large_macro
                    RAMTP1024X16 memory(.QA(bank_data[bank][lane*16+:16]),
                        .CLKA(clk),.CENA(!rd),.AA(ra),.CLKB(write_clock),.CENB(!wr),.WENB(wen),.AB(wa),.DB(padded_data[lane*16+:16]),
                        .EMAA(3'd2),.EMAB(3'd2),.RET1N(1'b1),.COLLDISN(1'b1));
                end else begin:small_macro
                    RAMTP128X16 memory(.QA(bank_data[bank][lane*16+:16]),
                        .CLKA(clk),.CENA(!rd),.AA(ra),.CLKB(write_clock),.CENB(!wr),.WENB(wen),.AB(wa),.DB(padded_data[lane*16+:16]),
                        .EMAA(3'd2),.EMAB(3'd2),.RET1N(1'b1),.COLLDISN(1'b1));
                end
            end else begin:sp
                wire [MACRO_AW-1:0] address=wr ? wa : ra;
                if(LARGE)begin:large_macro
                    RAMSP1024X16 memory(.CLK(clk),.CEN(!(rd || wr)),.GWEN(!wr),.WEN(wen),.A(address),
                        .D(padded_data[lane*16+:16]),.Q(bank_data[bank][lane*16+:16]),.EMA(3'd2),.EMAW(2'd0),.RET1N(1'b1));
                end else begin:small_macro
                    RAMSP128X16 memory(.CLK(clk),.CEN(!(rd || wr)),.GWEN(!wr),.WEN(wen),.A(address),
                        .D(padded_data[lane*16+:16]),.Q(bank_data[bank][lane*16+:16]),.EMA(3'd2),.EMAW(2'd0),.RET1N(1'b1));
                end
            end
        end
`ifndef SYNTHESIS
        always @(posedge clk)begin
            if(!DUAL_PORT && rd && wr)$fatal(1,"SRAM single-port read/write collision");
        end
`endif
    end endgenerate
`ifndef SYNTHESIS
    initial if(WIDTH<1 || DEPTH<1)$fatal(1,"Invalid SRAM geometry");
    always @(posedge clk)begin
        if(read_en && read_address>=DEPTH)$fatal(1,"SRAM read address out of range");
        if(write_en && write_address>=DEPTH)$fatal(1,"SRAM write address out of range");
        if(DUAL_PORT && read_en && write_en && read_address==write_address)$fatal(1,"SRAM same-address read/write collision is forbidden");
    end
`endif
 // Simulation-only bank/port inventory. Functional SRAM paths are unchanged.
 longint unsigned audit_reads=0,audit_writes=0,audit_idle=0,audit_window=0;
 always @(posedge clk)begin
  if(r3_memory_observation::observe)begin
   audit_window=audit_window+1;
   if(read_en)audit_reads=audit_reads+1;
   if(write_en)audit_writes=audit_writes+1;
   if(!read_en && !write_en)audit_idle=audit_idle+1;
   if(r3_memory_observation::close_window)
    $display("SRAM_INVENTORY scope=%m depth=%0d width=%0d dual_port=%0d macro_depth=%0d macro_count=%0d physical_bytes=%0d logical_bytes=%0d reads=%0d writes=%0d idle=%0d window=%0d",DEPTH,WIDTH,DUAL_PORT,MACRO_DEPTH,BANKS*LANES,BANKS*LANES*MACRO_DEPTH*2,(WIDTH*DEPTH+7)/8,audit_reads,audit_writes,audit_idle,audit_window);
  end
 end

endmodule
