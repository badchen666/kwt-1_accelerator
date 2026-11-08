// Collect the real quantizer's independent data/scale write streams and pack
// each four consecutive MXFP8 blocks into one reuse-buffer entry.  Requests
// must be issued in hardware entry order; padding blocks are ordinary zero
// quantization requests and therefore need no special datapath here.
module dma_quant_buffer_packer (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         start_valid,
    output wire         start_ready,
    input  wire [15:0]  cfg_block_count,
    input  wire         cfg_dst_is_weight,
    input  wire         cfg_dst_bank,
    input  wire [6:0]   cfg_dst_entry,
    input  wire         weight_active_bank,
    input  wire         activation_active_bank,
    input  wire         abort,
    output reg          busy,
    output reg          done_valid,
    output reg          error_valid,
    output reg  [7:0]   error_code,

    input  wire         data_valid,
    output wire         data_ready,
    input  wire [255:0] data,
    input  wire         scale_valid,
    output wire         scale_ready,
    input  wire [7:0]   scale,

    output reg          fill_valid,
    output reg          fill_is_weight,
    output reg          fill_bank,
    output reg  [6:0]   fill_entry,
    output reg  [1023:0] fill_data,
    output reg  [31:0]  fill_scale,
    output reg          fill_last
);
    localparam S_IDLE = 2'd0;
    localparam S_RUN  = 2'd1;
    localparam S_DONE = 2'd2;
    localparam S_DRAIN = 2'd3;
    localparam ERR_DESC_FIELD = 8'h02;
    localparam ERR_RANGE = 8'h05;
    localparam ERR_OWNERSHIP = 8'h09;

    reg [1:0] state;
    reg [15:0] block_count;
    reg dst_is_weight, dst_bank;
    reg [6:0] dst_entry;
    reg [15:0] data_count, scale_count, entry_count;
    reg [255:0] code [0:3];
    reg [7:0] scales [0:3];
    reg [3:0] code_valid, scale_valid_bits;
    integer i;

    wire [16:0] entries_needed = ({1'b0, cfg_block_count} + 17'd3) >> 2;
    wire [16:0] dst_end = {10'd0, cfg_dst_entry} + entries_needed;
    wire [1:0] data_lane = data_count[1:0];
    wire [1:0] scale_lane = scale_count[1:0];
    wire active_bank = cfg_dst_is_weight ? weight_active_bank : activation_active_bank;

    assign start_ready = state == S_IDLE;
    assign data_ready = state == S_RUN && !fill_valid &&
                        data_count < block_count && !code_valid[data_lane];
    assign scale_ready = state == S_RUN && !fill_valid &&
                         scale_count < block_count && !scale_valid_bits[scale_lane];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            busy <= 0;
            done_valid <= 0;
            error_valid <= 0;
            error_code <= 0;
            block_count <= 0;
            dst_is_weight <= 0;
            dst_bank <= 0;
            dst_entry <= 0;
            data_count <= 0;
            scale_count <= 0;
            entry_count <= 0;
            code_valid <= 0;
            scale_valid_bits <= 0;
            fill_valid <= 0;
            fill_is_weight <= 0;
            fill_bank <= 0;
            fill_entry <= 0;
            fill_data <= 0;
            fill_scale <= 0;
            fill_last <= 0;
            for (i = 0; i < 4; i = i + 1) begin
                code[i] <= 0;
                scales[i] <= 0;
            end
        end else begin
            done_valid <= 0;
            error_valid <= 0;
            fill_valid <= 0;

            case (state)
                S_IDLE: begin
                    if (start_valid) begin
                        if (cfg_block_count == 0) begin
                            error_valid <= 1;
                            error_code <= ERR_DESC_FIELD;
                        end else if (dst_end > 128) begin
                            error_valid <= 1;
                            error_code <= ERR_RANGE;
                        end else if (cfg_dst_bank == active_bank) begin
                            error_valid <= 1;
                            error_code <= ERR_OWNERSHIP;
                        end else begin
                            block_count <= cfg_block_count;
                            dst_is_weight <= cfg_dst_is_weight;
                            dst_bank <= cfg_dst_bank;
                            dst_entry <= cfg_dst_entry;
                            data_count <= 0;
                            scale_count <= 0;
                            entry_count <= 0;
                            code_valid <= 0;
                            scale_valid_bits <= 0;
                            busy <= 1;
                            state <= S_RUN;
                        end
                    end
                end

                S_RUN: begin
                    if (data_valid && data_ready) begin
                        code[data_lane] <= data;
                        code_valid[data_lane] <= 1;
                        data_count <= data_count + 1'b1;
                    end
                    if (scale_valid && scale_ready) begin
                        scales[scale_lane] <= scale;
                        scale_valid_bits[scale_lane] <= 1;
                        scale_count <= scale_count + 1'b1;
                    end

                    // This check uses the registered valid bits.  A pair that
                    // becomes complete on this edge is emitted on the next one.
                    if (!fill_valid && entry_count * 4 < block_count &&
                        ((code_valid == 4'hf && scale_valid_bits == 4'hf) ||
                         (data_count == block_count && scale_count == block_count &&
                          (code_valid & scale_valid_bits) == code_valid))) begin
                        fill_valid <= 1;
                        fill_is_weight <= dst_is_weight;
                        fill_bank <= dst_bank;
                        fill_entry <= dst_entry + entry_count[6:0];
                        fill_last <= (entry_count + 1'b1) * 4 >= block_count;
                        for (i = 0; i < 4; i = i + 1) begin
                            if (code_valid[i] && scale_valid_bits[i]) begin
                                fill_data[i*256 +: 256] <= code[i];
                                fill_scale[i*8 +: 8] <= scales[i];
                            end else begin
                                fill_data[i*256 +: 256] <= 0;
                                fill_scale[i*8 +: 8] <= 0;
                            end
                        end
                        code_valid <= 0;
                        scale_valid_bits <= 0;
                        entry_count <= entry_count + 1'b1;
                        if ((entry_count + 1'b1) * 4 >= block_count)
                            state <= S_DONE;
                    end
                end

                S_DONE: begin
                    done_valid <= 1;
                    busy <= 0;
                    state <= S_IDLE;
                end

                S_DRAIN: begin
                    busy <= 0;
                    state <= S_IDLE;
                end
            endcase

            if (abort && state != S_IDLE) begin
                busy <= 0;
                code_valid <= 0;
                scale_valid_bits <= 0;
                state <= S_DRAIN;
            end
        end
    end
endmodule
