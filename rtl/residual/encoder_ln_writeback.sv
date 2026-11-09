`timescale 1ns/1ps
// Shared-SRAM writeback for two-row LN Y beats and 528-bit MXFP8 Entries.
module encoder_ln_writeback (
    input wire clk,input wire rst_n,input wire [31:0] cfg_y_base,input wire [31:0] cfg_entry_base,input wire cfg_entry_to_sram,
    input wire y_valid,output wire y_ready,input wire [63:0] y_data,input wire [5:0] y_row_group,
    input wire [4:0] y_pair_index,input wire y_last,
    input wire entry_valid,output wire entry_ready,input wire [511:0] entry_data,input wire [15:0] entry_scale,
    input wire [6:0] entry_entry,input wire entry_last,
    output wire mem_wr_valid,input wire mem_wr_ready,output wire [31:0] mem_wr_addr,output wire [255:0] mem_wr_data,
    output wire [31:0] mem_wr_strb,output wire mem_wr_last,output wire [1:0] mem_wr_priority,
    output reg done_valid,output reg protocol_error,output wire [31:0] dbg_y_writes,output wire [31:0] dbg_entry_writes
);
    // Four 8-byte Y beats form one 32-byte line.  A two-row Entry occupies
    // two consecutive 128-byte source blocks, directly matching the DMA
    // BLOCKS_PER_ENTRY=2 packing rule: code at +0/+128, scale at +64/+192.
    reg [1:0] y_beat;reg [255:0] y_line;reg [5:0] y_line_group;reg [3:0] y_line_pair_base;
    reg entry_active;reg [511:0] entry_data_reg;reg [15:0] entry_scale_reg;reg [6:0] entry_id_reg;reg entry_last_reg;
    reg [1:0] entry_beat;reg [31:0] y_writes,entry_writes;
    assign entry_ready=cfg_entry_to_sram&&!entry_active;assign y_ready=!entry_active&&(y_beat!=3||mem_wr_ready);
    wire y_fire=y_valid&&y_ready;
    // Keep write-valid independent of write-ready to avoid a ready/valid loop.
    assign mem_wr_valid=entry_active||(!entry_active&&y_valid&&y_beat==3);
    wire [31:0] entry_offset={24'd0,entry_id_reg,1'b0}<<7;
    wire [31:0] y_offset={26'd0,y_line_group}*256+{28'd0,y_line_pair_base}*32;
    assign mem_wr_addr=entry_active?cfg_entry_base+entry_offset+(entry_beat[1]?128:0)+(entry_beat[0]?64:0):cfg_y_base+y_offset;
    assign mem_wr_data=entry_active?(entry_beat[0]?{248'd0,entry_scale_reg[entry_beat[1]*8+:8]}:
        entry_data_reg[entry_beat[1]*256+:256]):{y_data,y_line[191:0]};
    assign mem_wr_strb=entry_active?(entry_beat[0]?32'h00000001:32'hffffffff):32'hffffffff;
    assign mem_wr_last=(entry_active&&(entry_beat==3)&&entry_last_reg)||(!entry_active&&y_fire&&y_beat==3&&y_last);
    assign mem_wr_priority=3;wire mem_fire=mem_wr_valid&&mem_wr_ready;
    assign dbg_y_writes=y_writes;assign dbg_entry_writes=entry_writes;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            y_beat<=0;y_line<=0;y_line_group<=0;y_line_pair_base<=0;entry_active<=0;entry_data_reg<=0;entry_scale_reg<=0;
            entry_id_reg<=0;entry_last_reg<=0;entry_beat<=0;done_valid<=0;protocol_error<=0;y_writes<=0;entry_writes<=0;
        end else begin
            done_valid<=0;
            if(entry_valid&&entry_ready)begin entry_active<=1;entry_data_reg<=entry_data;entry_scale_reg<=entry_scale;entry_id_reg<=entry_entry;entry_last_reg<=entry_last;entry_beat<=0;end
            if(y_fire)begin
                if(y_pair_index[1:0]!=y_beat)protocol_error<=1;
                if(y_beat==0)begin y_line_group<=y_row_group;y_line_pair_base<=y_pair_index[4:2];end
                else if(y_row_group!=y_line_group||y_pair_index[4:2]!=y_line_pair_base)protocol_error<=1;
                y_line[y_beat*64+:64]<=y_data;
                if(y_beat==3)begin y_beat<=0;y_writes<=y_writes+1'b1;end else y_beat<=y_beat+1'b1;
            end
            if(entry_active&&mem_fire)begin
                if(entry_beat==3)begin entry_active<=0;entry_beat<=0;entry_writes<=entry_writes+1'b1;if(entry_last_reg)done_valid<=1;end
                else entry_beat<=entry_beat+1'b1;
            end
        end
    end
endmodule
