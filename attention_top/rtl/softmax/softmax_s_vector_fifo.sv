// 2x2 FX16 tile to 2-row x 2-column vector FIFO.
// Each tile is one column pair. Two 128x32-bit RAM banks retain the original
// depth while halving data width. LayerNorm random access uses the same ports.
module softmax_s_vector_fifo #(
    parameter integer COL_TILE_W = 6,
    parameter integer PAIR_W = COL_TILE_W + 1,
    parameter integer GROUP_PAIRS = 50,
    parameter integer LAST_COL_TILE = 49,
    parameter integer CHECK_GROUP_CREDIT = 1,
    parameter integer FFN_GROUP_PAIRS = 128,
    parameter integer FFN_LAST_COL_TILE = 127
) (
    input  wire clk, input wire rst_n, input wire ffn_mode,
    input  wire [8:0] cfg_ffn_group_pairs, input wire [6:0] cfg_ffn_last_col_tile,
    input  wire group_cmd_valid, output wire group_cmd_ready,
    input  wire [5:0] group_cmd_row_group,
    input  wire s_valid, output wire s_ready, input wire [63:0] s_data,
    input  wire [5:0] s_row_group, input wire [COL_TILE_W-1:0] s_col_tile,
    input  wire [3:0] s_row_valid, input wire [3:0] s_col_valid,
    input  wire s_last, input wire [7:0] s_convert_error,
    output wire s_out_valid, input wire s_out_ready,
    output reg [63:0] s_out_data, output wire [3:0] s_out_valid_mask,
    output wire [5:0] s_out_row_group, output wire [PAIR_W-1:0] s_out_pair_index,
    output wire s_out_last,
    output wire [7:0] credit_available, output wire [7:0] fifo_occupancy,
    output wire busy, output reg s_fifo_overflow, output reg s_fifo_underflow,
    output reg s_protocol_error, output reg s_convert_error_sticky,
    input wire ln_mode, input wire ln_wr_valid, output wire ln_wr_ready,
    input wire [6:0] ln_wr_addr, input wire [63:0] ln_wr_data,
    input wire ln_rd_valid, output wire ln_rd_ready, input wire [6:0] ln_rd_addr,
    output reg ln_rd_data_valid, output reg [63:0] ln_rd_data,
    output reg ln_protocol_error
);
    localparam integer DEPTH = 128;
    localparam integer TILE_W = 87 + COL_TILE_W;
    localparam integer META_W = 11 + PAIR_W;
    localparam integer READ_W = META_W + 64;

    wire [TILE_W-1:0] tile_in = {s_data, s_row_group, s_col_tile,
        s_row_valid, s_col_valid, s_last, s_convert_error};
    reg [TILE_W-1:0] tile_q0, tile_q1;
    reg [1:0] tile_count;
    wire tile_pop;
    wire tile_push_accept = !ln_mode && s_valid && ((tile_count < 2) || tile_pop);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin tile_q0 <= 0; tile_q1 <= 0; tile_count <= 0; end
        else case ({tile_push_accept, tile_pop})
            2'b10: begin
                if (tile_count == 0) tile_q0 <= tile_in; else tile_q1 <= tile_in;
                tile_count <= tile_count + 1'b1;
            end
            2'b01: begin
                if (tile_count == 2) tile_q0 <= tile_q1;
                tile_count <= tile_count - 1'b1;
            end
            2'b11: begin
                if (tile_count == 1) tile_q0 <= tile_in;
                else begin tile_q0 <= tile_q1; tile_q1 <= tile_in; end
            end
            default: begin end
        endcase
    end

    reg wr_active;
    reg [TILE_W-1:0] wr_tile;
    wire [63:0] wr_data;
    wire [5:0] wr_row_group;
    wire [COL_TILE_W-1:0] wr_col_tile;
    wire [3:0] wr_row_valid, wr_col_valid;
    wire wr_last;
    wire [7:0] wr_convert_error;
    assign {wr_data, wr_row_group, wr_col_tile, wr_row_valid, wr_col_valid,
        wr_last, wr_convert_error} = wr_tile;
    reg [6:0] wr_ptr, rd_ptr;
    reg [7:0] occupancy;
    wire fifo_rd_do;
    wire mem_wr_valid = !ln_mode && wr_active && occupancy < 128;
    assign tile_pop = !ln_mode && tile_count != 0 && (!wr_active || mem_wr_valid);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin wr_active <= 0; wr_tile <= 0; end
        else if (!wr_active) begin
            if (tile_pop) begin wr_tile <= tile_q0; wr_active <= 1; end
        end else if (mem_wr_valid) begin
            if (tile_pop) wr_tile <= tile_q0; else wr_active <= 0;
        end
    end

    reg [31:0] write_even, write_odd;
    reg [3:0] write_mask;
    integer row;
    always @* begin
        write_even = 0; write_odd = 0; write_mask = 0;
        for (row = 0; row < 2; row = row + 1) begin
            write_even[row*16 +: 16] = wr_data[row*32 +: 16];
            write_odd[row*16 +: 16] = wr_data[row*32+16 +: 16];
            write_mask[row*2] = wr_row_valid[row] && wr_col_valid[0];
            write_mask[row*2+1] = wr_row_valid[row] && wr_col_valid[1];
        end
    end
    wire [PAIR_W-1:0] write_pair_index = wr_col_tile;
    wire [META_W-1:0] write_meta = {wr_row_group, write_pair_index, wr_last, write_mask};

    reg [7:0] reserved_pairs;
    reg [49:0] group_active_mask;
    wire [8:0] selected_group_pairs = ffn_mode ? cfg_ffn_group_pairs : GROUP_PAIRS[8:0];
    wire [8:0] free_pairs_ext = 9'd128 - {1'b0, occupancy} - {1'b0, reserved_pairs};
    assign s_ready = !ln_mode && ((tile_count < 2) || tile_pop) && free_pairs_ext >= 2;
    assign group_cmd_ready = CHECK_GROUP_CREDIT != 0 && !ln_mode &&
        free_pairs_ext >= selected_group_pairs && group_cmd_row_group < 50 &&
        !group_active_mask[group_cmd_row_group];
    wire group_accept = group_cmd_valid && group_cmd_ready;
    assign credit_available = free_pairs_ext[7:0];
    assign fifo_occupancy = occupancy;

    reg [META_W-1:0] meta_mem [0:DEPTH-1];
    reg [META_W-1:0] meta_rd;
    wire ln_wr_do = ln_mode && ln_wr_valid;
    wire ln_rd_do = ln_mode && ln_rd_valid;
    wire ram_wr_valid = ln_mode ? ln_wr_do : mem_wr_valid;
    wire [6:0] ram_wr_addr = ln_mode ? ln_wr_addr : wr_ptr;
    wire ram_rd_valid = ln_mode ? ln_rd_do : fifo_rd_do;
    wire [6:0] ram_rd_addr = ln_mode ? ln_rd_addr : rd_ptr;
    reg [31:0] ln_write_even, ln_write_odd;
    always @* for (row = 0; row < 2; row = row + 1) begin
        ln_write_even[row*16 +: 16] = ln_wr_data[row*32 +: 16];
        ln_write_odd[row*16 +: 16] = ln_wr_data[row*32+16 +: 16];
    end
    wire [31:0] ram_write_even = ln_mode ? ln_write_even : write_even;
    wire [31:0] ram_write_odd = ln_mode ? ln_write_odd : write_odd;
    assign ln_wr_ready = ln_mode;
    assign ln_rd_ready = ln_mode;

`ifdef SOFTMAX_USE_SMIC40_SRAM
    wire [31:0] even_rd, odd_rd;
    softmax_sram_1r1w #(.WIDTH(32), .DEPTH(DEPTH), .ADDR_W(7)) u_even_ram (
        .clk(clk), .read_en(ram_rd_valid), .read_address(ram_rd_addr), .read_data(even_rd),
        .write_en(ram_wr_valid), .write_address(ram_wr_addr), .write_data(ram_write_even));
    softmax_sram_1r1w #(.WIDTH(32), .DEPTH(DEPTH), .ADDR_W(7)) u_odd_ram (
        .clk(clk), .read_en(ram_rd_valid), .read_address(ram_rd_addr), .read_data(odd_rd),
        .write_en(ram_wr_valid), .write_address(ram_wr_addr), .write_data(ram_write_odd));
    always @(posedge clk) begin
        if (mem_wr_valid) meta_mem[wr_ptr] <= write_meta;
        if (fifo_rd_do) meta_rd <= meta_mem[rd_ptr];
    end
`else
    reg [31:0] even_mem [0:DEPTH-1], odd_mem [0:DEPTH-1];
    reg [31:0] even_rd, odd_rd;
    always @(posedge clk) begin
        if (ram_wr_valid) begin
            even_mem[ram_wr_addr] <= ram_write_even;
            odd_mem[ram_wr_addr] <= ram_write_odd;
        end
        if (mem_wr_valid) meta_mem[wr_ptr] <= write_meta;
        if (ram_rd_valid) begin even_rd <= even_mem[ram_rd_addr]; odd_rd <= odd_mem[ram_rd_addr]; end
        if (fifo_rd_do) meta_rd <= meta_mem[rd_ptr];
    end
`endif
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) ln_rd_data_valid <= 0; else ln_rd_data_valid <= ln_rd_do;
    end
    always @* for (row = 0; row < 2; row = row + 1) begin
        ln_rd_data[row*32 +: 16] = even_rd[row*16 +: 16];
        ln_rd_data[row*32+16 +: 16] = odd_rd[row*16 +: 16];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin wr_ptr <= 0; rd_ptr <= 0; end
        else begin
            if (mem_wr_valid) wr_ptr <= wr_ptr == 127 ? 0 : wr_ptr + 1'b1;
            if (fifo_rd_do) rd_ptr <= rd_ptr == 127 ? 0 : rd_ptr + 1'b1;
        end
    end

    reg [READ_W-1:0] out_q0, out_q1;
    reg [1:0] out_count;
    reg rd_pending;
    wire out_pop = out_count != 0 && s_out_ready;
    wire out_push = rd_pending;
    wire [READ_W-1:0] out_push_data = {meta_rd, odd_rd, even_rd};
    reg [2:0] prefetch_space;
    always @* prefetch_space = 3'd2 - {1'b0,out_count} - {2'b0,rd_pending} + out_pop;
    assign fifo_rd_do = !ln_mode && occupancy != 0 && prefetch_space != 0;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin rd_pending <= 0; out_q0 <= 0; out_q1 <= 0; out_count <= 0; end
        else begin
            rd_pending <= fifo_rd_do;
            case ({out_push,out_pop})
                2'b10: begin
                    if (out_count == 0) out_q0 <= out_push_data; else out_q1 <= out_push_data;
                    out_count <= out_count + 1'b1;
                end
                2'b01: begin
                    if (out_count == 2) out_q0 <= out_q1;
                    out_count <= out_count - 1'b1;
                end
                2'b11: begin
                    if (out_count == 1) out_q0 <= out_push_data;
                    else begin out_q0 <= out_q1; out_q1 <= out_push_data; end
                end
                default: begin end
            endcase
        end
    end
    wire [META_W-1:0] out_meta;
    wire [31:0] out_odd, out_even;
    assign {out_meta,out_odd,out_even} = out_q0;
    assign s_out_valid = !ln_mode && out_count != 0;
    always @* begin
        s_out_data = 0;
        for (row = 0; row < 2; row = row + 1) begin
            s_out_data[row*32 +: 16] = out_even[row*16 +: 16];
            s_out_data[row*32+16 +: 16] = out_odd[row*16 +: 16];
        end
    end
    assign {s_out_row_group,s_out_pair_index,s_out_last,s_out_valid_mask} = out_meta;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin occupancy <= 0; reserved_pairs <= 0; group_active_mask <= 0; end
        else begin
            case ({mem_wr_valid,fifo_rd_do})
                2'b10: occupancy <= occupancy + 1'b1;
                2'b01: occupancy <= occupancy - 1'b1;
                default: occupancy <= occupancy;
            endcase
            if (CHECK_GROUP_CREDIT != 0) case ({group_accept,mem_wr_valid})
                2'b10: reserved_pairs <= reserved_pairs + selected_group_pairs[7:0];
                2'b01: reserved_pairs <= reserved_pairs - 1'b1;
                2'b11: reserved_pairs <= reserved_pairs + selected_group_pairs[7:0] - 1'b1;
                default: reserved_pairs <= reserved_pairs;
            endcase
            if (group_accept) group_active_mask[group_cmd_row_group] <= 1;
            if (mem_wr_valid && wr_last) group_active_mask[wr_row_group] <= 0;
        end
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_fifo_overflow <= 0; s_fifo_underflow <= 0; s_protocol_error <= 0;
            s_convert_error_sticky <= 0; ln_protocol_error <= 0;
        end else begin
            if (!ln_mode && s_valid && !tile_push_accept) s_fifo_overflow <= 1;
            if (fifo_rd_do && occupancy == 0) s_fifo_underflow <= 1;
            if (!ln_mode && s_valid &&
                s_last != (s_col_tile == (ffn_mode ? cfg_ffn_last_col_tile : LAST_COL_TILE)))
                s_protocol_error <= 1;
            if (CHECK_GROUP_CREDIT != 0 && mem_wr_valid && !group_active_mask[wr_row_group])
                s_protocol_error <= 1;
            if (CHECK_GROUP_CREDIT != 0 && mem_wr_valid && reserved_pairs == 0)
                s_protocol_error <= 1;
            if (mem_wr_valid && fifo_rd_do && wr_ptr == rd_ptr) s_protocol_error <= 1;
            if (mem_wr_valid && |wr_convert_error) s_convert_error_sticky <= 1;
            if (ln_mode && busy) ln_protocol_error <= 1;
            if (!ln_mode && (ln_wr_valid || ln_rd_valid)) ln_protocol_error <= 1;
        end
    end
    assign busy = wr_active || tile_count != 0 || occupancy != 0 ||
        out_count != 0 || rd_pending || reserved_pairs != 0;
endmodule
