// Shared LN64/FFN256 signed Q8.8 to MXFP8 Entry serializer.
// LN preserves start-pop timing; FFN preserves final-beat-pop timing.
module ln_gelu_q88_mxfp8_entry_packer (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          ffn_mode,
    input  wire          block_valid,
    output wire          block_ready,
    input  wire [2047:0] block_values,
    input  wire [67:0]   block_maxima,
    input  wire [4:0]    block_row_group,
    input  wire [2:0]    block_index,
    input  wire [3:0]    block_row_valid,
    input  wire          block_last,
    input  wire          dst_bank,
    output wire          fill_valid,
    input  wire          fill_ready,
    output wire          fill_bank,
    output wire [7:0]    fill_entry,
    output wire [1023:0] fill_data,
    output wire [31:0]   fill_scale,
    output wire          fill_last,
    output wire          busy,
    output reg           protocol_error
);
    reg encoding;
    reg [3:0] pair_index;
    reg [31:0] work_scale;
    reg [4:0] work_group;
    reg [2:0] work_block;
    reg [3:0] work_row_valid;
    reg work_last, work_bank, work_ffn_mode;
    reg [4:0] expected_group;
    reg [2:0] expected_block;
    reg entry_valid, entry_bank;
    reg [7:0] entry_address;
    reg [1023:0] entry_data;
    reg [31:0] entry_scale;
    reg entry_last;

    wire [31:0] selected_scales;
    genvar row;
    generate
        for (row = 0; row < 4; row = row + 1) begin : g_scales
            ln_q88_signed_scale u_scale (
                .block_maximum(block_maxima[row*17 +: 17]),
                .scale(selected_scales[row*8 +: 8])
            );
        end
    endgenerate

    wire [127:0] current_pair = block_values[pair_index*128 +: 128];
    wire [63:0] encoded_raw, encoded;
    genvar lane;
    generate
        for (lane = 0; lane < 8; lane = lane + 1) begin : g_e4m3
            ln_q88_signed_e4m3 u_encoder (
                .value(current_pair[lane*16 +: 16]),
                .scale(work_scale[(lane/2)*8 +: 8]),
                .code(encoded_raw[lane*8 +: 8])
            );
            assign encoded[lane*8 +: 8] = work_row_valid[lane/2] ?
                encoded_raw[lane*8 +: 8] : 8'h80;
        end
    endgenerate

    reg [1023:0] assembled_data;
    integer assemble_row;
    always @* begin
        assembled_data = pair_index == 4'd0 ? {128{8'h80}} : entry_data;
        for (assemble_row = 0; assemble_row < 4; assemble_row = assemble_row + 1)
            assembled_data[assemble_row*256 + pair_index*16 +: 16] =
                encoded[assemble_row*16 +: 16];
    end

    wire last_pair = pair_index == 4'd15;
    wire encode_ready = !entry_valid || fill_ready;
    assign block_ready = ffn_mode ? (encoding && last_pair && encode_ready) :
                                    ((!encoding || last_pair) && encode_ready);
    wire block_accept = block_valid && block_ready;
    wire block_start = ffn_mode ? (block_valid && !encoding && encode_ready) : block_accept;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            encoding <= 1'b0;
            pair_index <= 4'd0;
            work_scale <= 32'd0;
            work_group <= 5'd0;
            work_block <= 3'd0;
            work_row_valid <= 4'd0;
            work_last <= 1'b0;
            work_bank <= 1'b0;
            work_ffn_mode <= 1'b0;
            expected_group <= 5'd0;
            expected_block <= 3'd0;
            entry_valid <= 1'b0;
            entry_bank <= 1'b0;
            entry_address <= 8'd0;
            entry_data <= 1024'd0;
            entry_scale <= 32'd0;
            entry_last <= 1'b0;
            protocol_error <= 1'b0;
        end else begin
            if (entry_valid && fill_ready)
                entry_valid <= 1'b0;
            if (block_start) begin
                encoding <= 1'b1;
                pair_index <= 4'd0;
                work_scale[7:0] <= block_row_valid[0] ? selected_scales[7:0] : 8'd127;
                work_scale[15:8] <= block_row_valid[1] ? selected_scales[15:8] : 8'd127;
                work_scale[23:16] <= block_row_valid[2] ? selected_scales[23:16] : 8'd127;
                work_scale[31:24] <= block_row_valid[3] ? selected_scales[31:24] : 8'd127;
                work_group <= block_row_group;
                work_block <= block_index;
                work_row_valid <= block_row_valid;
                work_last <= block_last;
                work_bank <= dst_bank;
                work_ffn_mode <= ffn_mode;
                if (block_row_group != expected_group || block_index != expected_block ||
                    block_last != (block_index == (ffn_mode ? 3'd7 : 3'd1))) begin
                    protocol_error <= 1'b1;
                end
                expected_block <= (block_index == (ffn_mode ? 3'd7 : 3'd1)) ?
                                  3'd0 : block_index + 1'b1;
                if (block_index == (ffn_mode ? 3'd7 : 3'd1))
                    expected_group <= block_row_group + 1'b1;
            end
            if (encoding && encode_ready) begin
                entry_data <= assembled_data;
                if (last_pair) begin
                    encoding <= block_start;
                    entry_valid <= 1'b1;
                    entry_bank <= work_bank;
                    entry_address <= work_ffn_mode ?
                        ({work_group, 3'b000} + {5'd0, work_block}) :
                        ({2'b00, work_group, 1'b0} + {5'd0, work_block});
                    entry_scale <= work_scale;
                    entry_last <= work_last;
                end else begin
                    pair_index <= pair_index + 1'b1;
                end
            end
        end
    end

    assign fill_valid = entry_valid;
    assign fill_bank = entry_bank;
    assign fill_entry = entry_address;
    assign fill_data = entry_data;
    assign fill_scale = entry_scale;
    assign fill_last = entry_last;
    assign busy = encoding || entry_valid;
endmodule
