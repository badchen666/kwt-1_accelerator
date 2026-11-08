`timescale 1ns/1ps
// Shared-SRAM writeback for LN Q8.8 Y beats and optional MXFP8 Entries.
// Two adjacent 128-bit Y beats form one 32-byte write.  An Entry occupies a
// 160-byte slot: four data beats plus one four-byte scale beat.  Entry traffic
// temporarily backpressures Y; no full-matrix local buffer is introduced.
module encoder_ln_writeback (
    input wire clk,input wire rst_n,
    input wire [31:0] cfg_y_base,input wire [31:0] cfg_entry_base,
    input wire cfg_entry_to_sram,
    input wire y_valid,output wire y_ready,input wire [127:0] y_data,
    input wire [4:0] y_row_group,input wire [4:0] y_pair_index,input wire y_last,
    input wire entry_valid,output wire entry_ready,input wire [1023:0] entry_data,
    input wire [31:0] entry_scale,input wire [6:0] entry_entry,input wire entry_last,
    output wire mem_wr_valid,input wire mem_wr_ready,output wire [31:0] mem_wr_addr,
    output wire [255:0] mem_wr_data,output wire [31:0] mem_wr_strb,output wire mem_wr_last,
    output wire [1:0] mem_wr_priority,output reg done_valid,output reg protocol_error,
    output wire [31:0] dbg_y_writes,output wire [31:0] dbg_entry_writes
);
    reg have_even;
    reg [127:0] even_data;
    reg [4:0] even_row_group,even_pair_index;
    reg entry_active;
    reg [1023:0] entry_data_reg;
    reg [31:0] entry_scale_reg;
    reg [6:0] entry_id_reg;
    reg entry_last_reg;
    reg [2:0] entry_beat;
    reg [31:0] y_writes,entry_writes;

    assign entry_ready=cfg_entry_to_sram&&!entry_active;
    assign y_ready=!entry_active&&(!have_even||mem_wr_ready);
    wire y_fire=y_valid&&y_ready;
    wire y_mem_valid=have_even&&y_valid&&!entry_active;
    assign mem_wr_valid=entry_active||y_mem_valid;
    wire [31:0] entry_offset={25'd0,entry_id_reg}*160;
    wire [31:0] y_offset={27'd0,y_row_group}*512+{27'd0,y_pair_index[4:1]}*32;
    assign mem_wr_addr=entry_active?cfg_entry_base+entry_offset+{27'd0,entry_beat}*32:
        cfg_y_base+y_offset;
    assign mem_wr_data=entry_active?(entry_beat<4?entry_data_reg[entry_beat*256+:256]:{224'd0,entry_scale_reg}):
        {y_data,even_data};
    assign mem_wr_strb=entry_active?(entry_beat<4?32'hffffffff:32'h0000000f):32'hffffffff;
    assign mem_wr_last=(entry_active&&(entry_beat==4)&&entry_last_reg)||
        (!entry_active&&y_mem_valid&&y_last);
    assign mem_wr_priority=2'd3;
    wire mem_fire=mem_wr_valid&&mem_wr_ready;
    assign dbg_y_writes=y_writes;
    assign dbg_entry_writes=entry_writes;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n)begin
            have_even<=0;even_data<=0;even_row_group<=0;even_pair_index<=0;
            entry_active<=0;entry_data_reg<=0;entry_scale_reg<=0;entry_id_reg<=0;
            entry_last_reg<=0;entry_beat<=0;done_valid<=0;protocol_error<=0;
            y_writes<=0;entry_writes<=0;
        end else begin
            done_valid<=0;
            if(entry_valid&&entry_ready)begin
                entry_active<=1;entry_data_reg<=entry_data;entry_scale_reg<=entry_scale;
                entry_id_reg<=entry_entry;entry_last_reg<=entry_last;entry_beat<=0;
            end
            if(y_fire)begin
                if(!have_even)begin
                    if(y_pair_index[0])protocol_error<=1;
                    have_even<=1;even_data<=y_data;even_row_group<=y_row_group;
                    even_pair_index<=y_pair_index;
                end else begin
                    if(!y_pair_index[0]||(y_row_group!=even_row_group)||
                       (y_pair_index!=(even_pair_index+1'b1)))protocol_error<=1;
                    have_even<=0;y_writes<=y_writes+1'b1;
                end
            end
            if(entry_active&&mem_fire)begin
                if(entry_beat==4)begin
                    entry_active<=0;entry_beat<=0;entry_writes<=entry_writes+1'b1;
                    if(entry_last_reg)done_valid<=1;
                end else entry_beat<=entry_beat+1'b1;
            end
            if(y_mem_valid&&!mem_wr_ready)protocol_error<=protocol_error;
        end
    end
endmodule
