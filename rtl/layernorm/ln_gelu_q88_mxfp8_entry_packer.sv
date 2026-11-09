// Shared two-row LN64/FFN256 signed Q8.8 to 528-bit MXFP8 Entry serializer.
module ln_gelu_q88_mxfp8_entry_packer (
    input wire clk,input wire rst_n,input wire ffn_mode,input wire [2:0] cfg_ffn_last_block,
    input wire block_valid,output wire block_ready,
    input wire [1023:0] block_values,input wire [33:0] block_maxima,input wire [5:0] block_row_group,
    input wire [2:0] block_index,input wire [1:0] block_row_valid,input wire block_last,input wire dst_bank,
    output wire fill_valid,input wire fill_ready,output wire fill_bank,output wire [8:0] fill_entry,
    output wire [511:0] fill_data,output wire [15:0] fill_scale,output wire fill_last,
    output wire busy,output reg protocol_error
);
    reg encoding;reg [3:0] pair_index;reg [15:0] work_scale;reg [5:0] work_group;
    reg [2:0] work_block;reg [1:0] work_row_valid;reg work_last,work_bank,work_ffn_mode;
    reg [5:0] expected_group;reg [2:0] expected_block;reg expected_valid;reg entry_valid,entry_bank,entry_last;
    reg [8:0] entry_address;reg [511:0] entry_data;reg [15:0] entry_scale;
    wire [15:0] selected_scales;genvar row;
    generate for(row=0;row<2;row=row+1)begin:g_scales
        ln_q88_signed_scale u_scale(.block_maximum(block_maxima[row*17+:17]),.scale(selected_scales[row*8+:8]));
    end endgenerate
    wire [63:0] current_pair=block_values[pair_index*64+:64];wire [31:0] encoded_raw,encoded;genvar lane;
    generate for(lane=0;lane<4;lane=lane+1)begin:g_e4m3
        ln_q88_signed_e4m3 u_encoder(.value(current_pair[lane*16+:16]),.scale(work_scale[(lane/2)*8+:8]),.code(encoded_raw[lane*8+:8]));
        assign encoded[lane*8+:8]=work_row_valid[lane/2]?encoded_raw[lane*8+:8]:8'h80;
    end endgenerate
    reg [511:0] assembled_data;integer assemble_row;
    always @*begin
        assembled_data=pair_index==0?{64{8'h80}}:entry_data;
        for(assemble_row=0;assemble_row<2;assemble_row=assemble_row+1)
            assembled_data[assemble_row*256+pair_index*16+:16]=encoded[assemble_row*16+:16];
    end
    wire last_pair=pair_index==15,encode_ready=!entry_valid||fill_ready;
    assign block_ready=ffn_mode?(encoding&&last_pair&&encode_ready):((!encoding||last_pair)&&encode_ready);
    wire block_accept=block_valid&&block_ready;
    wire block_start=ffn_mode?(block_valid&&!encoding&&encode_ready):block_accept;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            encoding<=0;pair_index<=0;work_scale<=0;work_group<=0;work_block<=0;work_row_valid<=0;
            work_last<=0;work_bank<=0;work_ffn_mode<=0;expected_group<=0;expected_block<=0;expected_valid<=0;
            entry_valid<=0;entry_bank<=0;entry_address<=0;entry_data<=0;entry_scale<=0;entry_last<=0;protocol_error<=0;
        end else begin
            if(entry_valid&&fill_ready)entry_valid<=0;
            if(block_start)begin
                encoding<=1;pair_index<=0;expected_valid<=1;
                work_scale[7:0]<=block_row_valid[0]?selected_scales[7:0]:8'd127;
                work_scale[15:8]<=block_row_valid[1]?selected_scales[15:8]:8'd127;
                work_group<=block_row_group;work_block<=block_index;work_row_valid<=block_row_valid;
                work_last<=block_last;work_bank<=dst_bank;work_ffn_mode<=ffn_mode;
                if((expected_valid&&block_row_group!=expected_group)||block_index!=expected_block||
                    block_last!=(block_index==(ffn_mode?cfg_ffn_last_block:3'd1)))protocol_error<=1;
                expected_block<=(block_index==(ffn_mode?cfg_ffn_last_block:3'd1))?0:block_index+1'b1;
                if(block_index==(ffn_mode?cfg_ffn_last_block:3'd1))expected_group<=block_row_group+1'b1;
                else if(!expected_valid)expected_group<=block_row_group;
            end
            if(encoding&&encode_ready)begin
                entry_data<=assembled_data;
                if(last_pair)begin
                    encoding<=block_start;entry_valid<=1;entry_bank<=work_bank;
                    entry_address<=work_ffn_mode?({work_group,3'b000}+{5'd0,work_block}):
                        ({1'b0,work_group,1'b0}+{5'd0,work_block});
                    entry_scale<=work_scale;entry_last<=work_last;
                end else pair_index<=pair_index+1'b1;
            end
        end
    end
    assign fill_valid=entry_valid;assign fill_bank=entry_bank;assign fill_entry=entry_address;
    assign fill_data=entry_data;assign fill_scale=entry_scale;assign fill_last=entry_last;assign busy=encoding||entry_valid;
endmodule
