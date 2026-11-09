// Shared-SRAM MXFP8 blocks to Weight reuse-buffer entries.
// Each source block contributes code at block_base and scale at block_base+64.
// BLOCKS_PER_ENTRY=2 forms one 528-bit entry for the 2x2 array; the legacy
// four-block geometry remains available for focused compatibility tests.
module dma_weight_adapter #(
    parameter SRAM_SIZE = 32'd524288,
    parameter BLOCKS_PER_ENTRY = 2
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         start_valid,
    output wire         start_ready,
    input  wire [31:0]  cfg_src_base,
    input  wire [31:0]  cfg_src_stride,
    input  wire [15:0]  cfg_block_count,
    input  wire         cfg_dst_bank,
    input  wire [6:0]   cfg_dst_entry,
    input  wire [1:0]   cfg_priority,
    input  wire         buffer_active_bank,
    input  wire         abort,
    output reg          busy,
    output reg          done_valid,
    output reg          error_valid,
    output reg  [7:0]   error_code,
    output reg  [31:0]  error_addr,

    output wire         mem_rd_req_valid,
    input  wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire         mem_rd_req_last,
    output wire [1:0]   mem_rd_req_priority,
    output wire         mem_rd_req_credit,
    input  wire         mem_rd_resp_valid,
    input  wire [255:0] mem_rd_resp_data,
    input  wire         mem_rd_resp_last,

    output reg          fill_valid,
    output reg          fill_bank,
    output reg  [6:0]   fill_entry,
    output reg  [BLOCKS_PER_ENTRY*256-1:0] fill_data,
    output reg  [BLOCKS_PER_ENTRY*8-1:0] fill_scale,
    output reg          fill_last
);
    localparam S_IDLE  = 2'd0;
    localparam S_RUN   = 2'd1;
    localparam S_DONE  = 2'd2;
    localparam S_DRAIN = 2'd3;
    localparam BLOCK_SHIFT = (BLOCKS_PER_ENTRY == 2) ? 1 : 2;
    localparam LANE_W = (BLOCKS_PER_ENTRY == 2) ? 1 : 2;
    localparam ERR_DESC_FIELD = 8'h02;
    localparam ERR_ALIGN      = 8'h04;
    localparam ERR_RANGE      = 8'h05;
    localparam ERR_RESP       = 8'h06;
    localparam ERR_OWNERSHIP  = 8'h09;

    reg [1:0] state;
    reg [31:0] src_base, src_stride;
    reg [15:0] block_count;
    reg dst_bank;
    reg [6:0] dst_entry;
    reg [1:0] priority_reg;
    reg [15:0] req_block, resp_block;
    reg req_phase, resp_phase;
    reg [3:0] outstanding;
    reg [255:0] code [0:BLOCKS_PER_ENTRY-1];
    reg [7:0] scale [0:BLOCKS_PER_ENTRY-1];
    integer i;

    wire [16:0] entries_needed = ({1'b0, cfg_block_count} + BLOCKS_PER_ENTRY - 1) >> BLOCK_SHIFT;
    wire [16:0] dst_end = {10'd0, cfg_dst_entry} + entries_needed;
    wire [63:0] last_scale_addr = {32'd0, cfg_src_base} +
                                  ({48'd0, cfg_block_count} - 64'd1) *
                                  {32'd0, cfg_src_stride} + 64'd64;
    wire cfg_unaligned = cfg_src_base[4:0] != 0 || cfg_src_stride[4:0] != 0;
    wire cfg_bad_field = cfg_block_count == 0 || cfg_src_stride < 128 ||
                         (BLOCKS_PER_ENTRY != 2 && BLOCKS_PER_ENTRY != 4);
    wire cfg_bad_range = dst_end > 128 || last_scale_addr + 64'd32 > {32'd0, SRAM_SIZE};
    wire req_fire = mem_rd_req_valid && mem_rd_req_ready;
    wire [LANE_W-1:0] resp_lane = resp_block[LANE_W-1:0];
    wire response_last_expected = resp_phase && resp_block == block_count - 1;

    assign start_ready = state == S_IDLE;
    assign mem_rd_req_valid = state == S_RUN && req_block < block_count && outstanding < 8;
    assign mem_rd_req_addr = src_base + req_block * src_stride + (req_phase ? 32'd64 : 32'd0);
    assign mem_rd_req_last = req_phase && req_block == block_count - 1;
    assign mem_rd_req_priority = priority_reg;
    assign mem_rd_req_credit = 1'b1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            busy <= 0;
            done_valid <= 0;
            error_valid <= 0;
            error_code <= 0;
            error_addr <= 0;
            src_base <= 0;
            src_stride <= 0;
            block_count <= 0;
            dst_bank <= 0;
            dst_entry <= 0;
            priority_reg <= 0;
            req_block <= 0;
            resp_block <= 0;
            req_phase <= 0;
            resp_phase <= 0;
            outstanding <= 0;
            fill_valid <= 0;
            fill_bank <= 0;
            fill_entry <= 0;
            fill_data <= 0;
            fill_scale <= 0;
            fill_last <= 0;
            for (i = 0; i < BLOCKS_PER_ENTRY; i = i + 1) begin
                code[i] <= 0;
                scale[i] <= 0;
            end
        end else begin
            done_valid <= 0;
            error_valid <= 0;
            fill_valid <= 0;

            case ({req_fire, mem_rd_resp_valid})
                2'b10: outstanding <= outstanding + 1'b1;
                2'b01: outstanding <= outstanding - 1'b1;
                default: begin end
            endcase

            if (req_fire) begin
                if (req_phase) begin
                    req_phase <= 0;
                    req_block <= req_block + 1'b1;
                end else begin
                    req_phase <= 1;
                end
            end

            case (state)
                S_IDLE: begin
                    if (start_valid) begin
                        if (cfg_unaligned) begin
                            error_valid <= 1;
                            error_code <= ERR_ALIGN;
                            error_addr <= cfg_src_base;
                        end else if (cfg_bad_field) begin
                            error_valid <= 1;
                            error_code <= ERR_DESC_FIELD;
                            error_addr <= cfg_src_base;
                        end else if (cfg_bad_range) begin
                            error_valid <= 1;
                            error_code <= ERR_RANGE;
                            error_addr <= cfg_src_base;
                        end else if (cfg_dst_bank == buffer_active_bank) begin
                            error_valid <= 1;
                            error_code <= ERR_OWNERSHIP;
                            error_addr <= {24'd0, cfg_dst_bank, cfg_dst_entry};
                        end else begin
                            src_base <= cfg_src_base;
                            src_stride <= cfg_src_stride;
                            block_count <= cfg_block_count;
                            dst_bank <= cfg_dst_bank;
                            dst_entry <= cfg_dst_entry;
                            priority_reg <= cfg_priority;
                            req_block <= 0;
                            resp_block <= 0;
                            req_phase <= 0;
                            resp_phase <= 0;
                            busy <= 1;
                            state <= S_RUN;
                        end
                    end
                end

                S_RUN: begin
                    if (mem_rd_resp_valid) begin
                        if (mem_rd_resp_last != response_last_expected) begin
                            error_valid <= 1;
                            error_code <= ERR_RESP;
                            error_addr <= src_base + resp_block * src_stride +
                                          (resp_phase ? 32'd64 : 32'd0);
                            state <= S_DRAIN;
                        end else if (!resp_phase) begin
                            code[resp_lane] <= mem_rd_resp_data;
                            resp_phase <= 1;
                        end else begin
                            resp_phase <= 0;
                            resp_block <= resp_block + 1'b1;
                            if (resp_lane == BLOCKS_PER_ENTRY-1 || resp_block == block_count - 1) begin
                                fill_valid <= 1;
                                fill_bank <= dst_bank;
                                fill_entry <= dst_entry + (resp_block >> BLOCK_SHIFT);
                                fill_last <= resp_block == block_count - 1;
                                for (i = 0; i < BLOCKS_PER_ENTRY; i = i + 1) begin
                                    if (i < resp_lane) begin
                                        fill_data[i*256 +: 256] <= code[i];
                                        fill_scale[i*8 +: 8] <= scale[i];
                                    end else if (i == resp_lane) begin
                                        fill_data[i*256 +: 256] <= code[i];
                                        fill_scale[i*8 +: 8] <= mem_rd_resp_data[7:0];
                                    end else begin
                                        fill_data[i*256 +: 256] <= 0;
                                        fill_scale[i*8 +: 8] <= 0;
                                    end
                                end
                                if (resp_block == block_count - 1)
                                    state <= S_DONE;
                            end else begin
                                scale[resp_lane] <= mem_rd_resp_data[7:0];
                            end
                        end
                    end
                end

                S_DONE: begin
                    done_valid <= 1;
                    busy <= 0;
                    state <= S_IDLE;
                end

                S_DRAIN: begin
                    if (outstanding == 0) begin
                        busy <= 0;
                        state <= S_IDLE;
                    end
                end
            endcase

            if (abort && state != S_IDLE)
                state <= S_DRAIN;
        end
    end
endmodule
