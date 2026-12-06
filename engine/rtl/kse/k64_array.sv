`default_nettype none

// Eight physical dot lanes fed by a pipelined, skewed SRAM weight store.
// The loader and attention return path each honor ld_busy.
module k64_array (
    input  wire clk, rst_n,
    input  wire [31:0] ld_row_we, ld_col_we,
    input  wire [255:0] ld_row_data, ld_col_data,
    input  wire [3:0] ld_slot,
    input  wire ld_w4,
    output wire ld_busy,
    input  wire in_valid, in_first, in_last, in_w4, in_uns, in_pair,
    input  wire [255:0] in_a,
    input  wire [3:0] in_slot,
    input  wire [15:0] in_tag,
    output wire stall,
    output reg out_valid,
    output reg [191:0] out_acc,
    output reg [1:0] out_slice,
    output reg [15:0] out_tag
);
    reg [3:0] collected, beat_count;
    reg [2:0] beat;
    reg [1:0] slice, base_slot;
    reg issuing, row_w4, row_uns, weight_active;
    reg [15:0] row_tag, second_tag;
    reg collect_second, pair_issuing, issue_second;
    reg [255:0] a_store [0:7];
    wire [3:0] index = in_first ? (collect_second ? 4'd2 : 4'd0) : collected;
    wire [3:0] write_count = index + 4'd1;
    wire last_beat = {1'b0, beat} == beat_count - 4'd1;
    wire [1:0] read_slot = base_slot + beat[1:0];
    wire [2:0] a_index = issue_second ? 3'd2 : row_w4 ? {beat[1:0], 1'b0} : beat;
    wire [511:0] a_pair = {row_w4 ? a_store[a_index | 3'd1] : 256'd0, a_store[a_index]};

    wire sram_read, sram_write, weight_valid;
    wire feed_fire = issuing && weight_valid;
    // Keep B buffered after the first row consumes this slice.
    wire release_weight = feed_fire && (!pair_issuing || issue_second);
    wire [1:0] next_slot = base_slot + (last_beat ? 2'd0 : beat[1:0] + 2'd1);
    wire [1:0] next_slice = slice + 2'(last_beat);
    wire [2047:0] weight_bytes;
    k64_weight_sram_flow #(.MACROS_PER_BANK(6), .REORDER_WEIGHTS(0)) u_weights (
        .clk(clk), .rst_n(rst_n), .row_mask(ld_row_we), .col_mask(ld_col_we),
        .row_data(ld_row_data), .col_data(ld_col_data), .ld_slot(ld_slot), .ld_w4(ld_w4),
        .ld_busy(ld_busy), .rd_req(weight_active), .rd_take(release_weight), .rd_last(last_beat && slice == 3),
        .rd_slot(read_slot), .rd_slice(slice), .next_slot(next_slot), .next_slice(next_slice),
        .rd_cmd(sram_read), .wr_cmd(sram_write), .rd_valid(weight_valid), .weight_bytes(weight_bytes)
    );

    // A row-store response is already in flight when the next request stalls.
    assign stall = issuing || (in_valid && in_last && (!in_pair || collect_second));
    always @(posedge clk) begin
        if (!rst_n) begin
            collected <= 0;
            beat_count <= 0;
            beat <= 0;
            slice <= 0;
            issuing <= 0;
            weight_active <= 0;
            collect_second <= 0;
            pair_issuing <= 0;
            issue_second <= 0;
        end else begin
            if (in_valid) begin
                a_store[index[2:0]] <= in_a;
                collected <= write_count;
                if (in_first && !collect_second) begin
                    // The first bank read can overlap the remaining A returns.
                    weight_active <= 1;
                    beat <= 0;
                    slice <= 0;
                    base_slot <= in_w4 ? in_slot[2:1] : in_slot[1:0];
                    row_w4 <= in_w4;
                    row_uns <= in_uns;
                end
                if (in_last && in_pair && !collect_second) begin
                    row_tag <= in_tag;
                    collect_second <= 1;
                end else if (in_last) begin
                    if (collect_second) second_tag <= in_tag;
                    else row_tag <= in_tag;
                    beat_count <= collect_second ? 4'd1 : in_w4 ? write_count >> 1 : write_count;
                    pair_issuing <= collect_second;
                    collect_second <= 0;
                    issuing <= 1;
                    beat <= 0;
                    slice <= 0;
                end
            end
            if (feed_fire) issue_second <= pair_issuing && !issue_second;
            if (release_weight) begin
                if (last_beat) begin
                    beat <= 0;
                    if (slice == 3) begin
                        issuing <= 0;
                        weight_active <= 0;
                    end else slice <= slice + 2'd1;
                end else beat <= beat + 3'd1;
            end
        end
    end

    // Permute the one broadcast activation instead of eight weight vectors.
    wire [511:0] a_ordered;
    for (genvar k = 0; k < 32; k = k + 1) begin : g_a_order
        wire [1:0] permutation = 6 == 6 && k >= 24 ? {1'b0, slice[0]} : slice;
        wire [4:0] source = 5'(k) ^ {2'b00, permutation, 1'b0};
        assign a_ordered[8*k +: 8] = a_pair[8*source +: 8];
        assign a_ordered[256+8*k +: 8] = a_pair[256+8*source +: 8];
    end

    reg feed_valid, feed_last, feed_w4, feed_uns;
    reg [511:0] a_feed;
    // Isolate the two activation buses before broadcasting to all eight dots.
    wire [511:0] a_mx4 = feed_w4 ? a_feed : '0;
    wire [255:0] a_int = feed_w4 ? '0 : a_feed[255:0];
    // 3*a is independent of the weight code and shared by all eight dots.
    wire [639:0] a_three;
    for (genvar k = 0; k < 64; k = k + 1) begin : g_a_three
        wire signed [9:0] a_ext = {{2{a_mx4[8*k+7]}}, a_mx4[8*k +: 8]};
        assign a_three[10*k +: 10] = a_ext + (a_ext <<< 1);
    end
    reg [1:0] slice_pipe [0:5];
    reg [15:0] tag_pipe [0:5];
    wire [7:0] lane_done;
    wire [191:0] lane_result;
    always @(posedge clk) begin
        if (!rst_n) begin
            feed_valid <= 0;
            out_valid <= 0;
        end else begin
            feed_valid <= feed_fire;
            if (feed_fire) begin
                feed_last <= last_beat;
                feed_w4 <= row_w4;
                feed_uns <= row_uns;
                a_feed <= a_ordered;
                slice_pipe[0] <= slice;
                tag_pipe[0] <= issue_second ? second_tag : row_tag;
            end
            for (integer stage = 1; stage <= 5; stage = stage + 1) begin
                slice_pipe[stage] <= slice_pipe[stage-1];
                tag_pipe[stage] <= tag_pipe[stage-1];
            end
            out_valid <= lane_done[0];
            if (lane_done[0]) begin
                out_acc <= lane_result;
                out_slice <= slice_pipe[5];
                out_tag <= tag_pipe[5];
            end
        end
    end

    for (genvar lane = 0; lane < 8; lane = lane + 1) begin : g_bank
        wire [255:0] int8_weights = weight_bytes[256*lane +: 256];
        wire [255:0] e2m1_weights;
        for (genvar k = 0; k < 32; k = k + 1) begin : g_k
            assign e2m1_weights[4*k +: 4] = int8_weights[8*k +: 4];
            assign e2m1_weights[128+4*k +: 4] = int8_weights[8*k+4 +: 4];
        end
        k64_dot llmt (
            .clk(clk), .rst_n(rst_n), .in_valid(feed_valid), .in_last(feed_last),
            .in_mx4(feed_w4), .in_unsigned(feed_uns), .a(a_int), .a_mx4(a_mx4), .a_three(a_three),
            .b_int(feed_w4 ? 256'd0 : int8_weights),
            .b_mx4(feed_w4 ? e2m1_weights : 256'd0),
            .out_valid(lane_done[lane]), .out_acc(lane_result[24*lane +: 24])
        );
    end

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n) begin
        if ((in_valid && issuing) || (in_valid && index > 7))
            $fatal(1, "K64 SRAM activation staging overwritten");
        if (in_valid && in_first && in_w4 && in_slot[0])
            $fatal(1, "K64 SRAM pair started at an odd slot");
        if (in_valid && in_last && in_w4 && write_count[0])
            $fatal(1, "K64 SRAM weight pair is missing its K32 half");
        if (in_valid && ((collect_second && !in_pair) ||
            (in_pair && (!in_w4 || in_tag[0] != collect_second ||
                         (in_last && write_count != (collect_second ? 4'd4 : 4'd2))))))
            $fatal(1, "K64 reuse requires two adjacent single-block W4 rows");
        if (in_valid && collect_second && in_first && in_slot[2:1] != base_slot)
            $fatal(1, "K64 paired rows used different weight slots");
        if (in_valid && collect_second && in_last && in_tag != row_tag + 16'd1)
            $fatal(1, "K64 paired row tags were not consecutive");
        if (lane_done != {8{lane_done[0]}})
            $fatal(1, "K64 SRAM dot lanes lost synchronization");
    end
`endif
endmodule

`default_nettype none

// One assembled K64/INT8 operand per lane. The tail return of one operand and
// the first read of its successor can share an edge. No second tile is held.
module k64_weight_sram_flow #(
    parameter int MACROS_PER_BANK = 4,
    parameter bit REORDER_WEIGHTS = 1
) (
    input  wire clk, rst_n,
    input  wire [31:0] row_mask, col_mask,
    input  wire [255:0] row_data, col_data,
    input  wire [3:0] ld_slot,
    input  wire ld_w4,
    output wire ld_busy,
    input  wire rd_req, rd_take, rd_last,
    input  wire [1:0] rd_slot, rd_slice, next_slot, next_slice,
    output wire rd_cmd, wr_cmd, rd_valid,
    output wire [2047:0] weight_bytes
);
    localparam int READ_GROUPS = MACROS_PER_BANK == 4 ? 4 : MACROS_PER_BANK == 6 ? 3 : 2;
    localparam int MAIN_MACROS = MACROS_PER_BANK == 8 ? 8 : 4;
    localparam int MAIN_PAIRS = MAIN_MACROS * READ_GROUPS;
    localparam int MAIN_BITS = MAIN_PAIRS * 16;
    localparam bit HAS_SIDE = MACROS_PER_BANK == 6;
    localparam logic [1:0] LAST_READ = 2'(READ_GROUPS - 1);

    function automatic logic [1:0] first_four(input logic [3:0] mask);
        return mask[0] ? 2'd0 : mask[1] ? 2'd1 : mask[2] ? 2'd2 : 2'd3;
    endfunction

    reg wr_column, wr_w4;
    reg [31:0] wr_mask;
    reg [255:0] wr_data;
    reg [2:0] wr_slot;
    reg [15:0] wr_segments;
    reg [1:0] wr_step;
    wire has_column = |col_mask;
    wire ld_req = |row_mask || has_column;

    wire [15:0] row_pairs;
    wire [3:0] column_slices, active_quarters;
    for (genvar n = 0; n < 16; n = n + 1) begin : g_pair
        assign row_pairs[n] = |row_mask[2*n +: 2];
    end
    for (genvar n = 0; n < 4; n = n + 1) begin : g_slice
        assign column_slices[n] = |col_mask[8*n +: 8];
        assign active_quarters[n] = |wr_segments[4*n +: 4];
    end

    wire [1:0] quarter = first_four(active_quarters);
    wire [3:0] wr_index = {quarter, first_four(wr_segments[4*quarter +: 4])};
    wire [1:0] wr_col_slice = wr_index[1:0];
    wire [7:0] wr_col_enable = wr_mask[8*wr_col_slice +: 8];
    wire [1:0] wr_row_enable = wr_mask[2*wr_index +: 2];
    wire [1:0] wr_pair = wr_w4 ? wr_slot[2:1] : wr_slot[1:0];
    wire side_row = HAS_SIDE && wr_index >= 4'(MAIN_PAIRS);
    wire wr_segment_last = wr_column ? wr_step == LAST_READ : !side_row || wr_step[0];
    assign wr_cmd = rst_n && |wr_segments;
    assign ld_busy = wr_cmd || ld_req;

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_segments <= 0;
            wr_step <= 0;
        end else if (wr_cmd) begin
            if (wr_segment_last) begin
                wr_step <= 0;
                wr_segments <= wr_segments & ~(16'b1 << wr_index);
            end else begin
                wr_step <= wr_step + 2'd1;
            end
        end else if (ld_req) begin
            wr_column <= has_column;
            wr_w4 <= ld_w4;
            wr_mask <= has_column ? col_mask : row_mask;
            wr_data <= has_column ? col_data : row_data;
            wr_slot <= ld_slot[2:0];
            wr_segments <= has_column ? {12'b0, column_slices} : row_pairs;
        end
    end

    reg [1:0] rd_group;
    reg rd_sent, rd_pending, rd_buffered;
    reg [1:0] rd_group_q, rd_slice_q;
    wire [1:0] cmd_group = rd_take ? 2'd0 : rd_group;
    wire [1:0] cmd_slot = rd_take ? next_slot : rd_slot;
    wire [1:0] cmd_slice = rd_take ? next_slice : rd_slice;
    assign rd_cmd = rst_n && !wr_cmd && (rd_take ? !rd_last : rd_req && !rd_sent);
    assign rd_valid = rd_buffered || (rd_pending && rd_group_q == LAST_READ);

    always @(posedge clk) begin
        if (!rst_n) begin
            rd_pending <= 0;
            rd_group <= 0;
            rd_sent <= 0;
            rd_buffered <= 0;
        end else begin
            rd_pending <= rd_cmd;
            rd_buffered <= rd_valid && !rd_take;
            if (rd_take) begin
                rd_group <= 0;
                rd_sent <= 0;
            end
            if (rd_cmd) begin
                rd_group <= cmd_group + 2'd1;
                rd_sent <= cmd_group == LAST_READ;
                rd_group_q <= cmd_group;
                rd_slice_q <= cmd_slice;
            end
        end
    end

    // A read group clocks two branches of four banks to limit fanout.
    // For 96-bit banks the first two groups also clock the matching side plane.
    wire [2*READ_GROUPS-1:0] capture_clk;
    wire [READ_GROUPS-1:0] capture_enable;
    for (genvar g = 0; g < READ_GROUPS; g = g + 1) begin : g_return
        assign capture_enable[g] = rd_pending && rd_group_q == 2'(g);
        for (genvar branch = 0; branch < 2; branch = branch + 1) begin : g_branch
            k64_icg u_gate (.clk(clk), .enable(capture_enable[g]), .gclk(capture_clk[2*g+branch]));
        end
    end

    wire [8*MAIN_BITS-1:0] primary;
    k64_skew_plane #(.MACROS(MAIN_MACROS), .GROUPS(READ_GROUPS), .BASE_PAIR(0), .REORDER(REORDER_WEIGHTS)) u_primary (
        .clk(clk), .write(wr_cmd), .wr_column(wr_column), .wr_w4(wr_w4), .wr_high(wr_slot[0]),
        .wr_slot(wr_pair), .wr_index(wr_index), .wr_step(wr_step), .wr_col_enable(wr_col_enable),
        .wr_row_enable(wr_row_enable), .wr_data(wr_data),
        .read(rd_cmd), .rd_slot(cmd_slot), .rd_slice(cmd_slice), .rd_group(cmd_group),
        .capture_clk(capture_clk), .rd_slice_q(rd_slice_q), .assembled(primary)
    );

    if (HAS_SIDE) begin : g_side
        wire [8*64-1:0] side;
        k64_skew_plane #(.MACROS(2), .GROUPS(2), .BASE_PAIR(12), .REORDER(REORDER_WEIGHTS)) u_side (
            .clk(clk), .write(wr_cmd), .wr_column(wr_column), .wr_w4(wr_w4), .wr_high(wr_slot[0]),
            .wr_slot(wr_pair), .wr_index(wr_index), .wr_step(wr_step), .wr_col_enable(wr_col_enable),
            .wr_row_enable(wr_row_enable), .wr_data(wr_data),
            .read(rd_cmd), .rd_slot(cmd_slot), .rd_slice(cmd_slice), .rd_group(cmd_group),
            .capture_clk(capture_clk[3:0]), .rd_slice_q(rd_slice_q), .assembled(side)
        );
        for (genvar lane = 0; lane < 8; lane = lane + 1) begin : g_join
            assign weight_bytes[256*lane +: 256] = {side[64*lane +: 64], primary[MAIN_BITS*lane +: MAIN_BITS]};
        end
    end else begin : g_full
        assign weight_bytes = primary;
    end

`ifndef SYNTHESIS
    initial if (MACROS_PER_BANK != 4 && MACROS_PER_BANK != 6 && MACROS_PER_BANK != 8)
        $fatal(1, "Invalid K64 flow bank geometry");
    always @(posedge clk) if (rst_n) begin
        if (ld_req && (wr_cmd || ((|row_mask) && has_column)))
            $fatal(1, "K64 flow SRAM load violated its single-request contract");
        if (ld_req && ld_w4 && ld_slot[3])
            $fatal(1, "K64 flow SRAM W4 slot out of range");
        if ((rd_cmd && wr_cmd) || (rd_take && !rd_valid))
            $fatal(1, "K64 flow SRAM read/write or return handshake violated");
    end
`endif
endmodule

// In a plane, the C8 slice is XORed into the low K-pair index to select
// the macro. Each visible read still gathers consecutive K bytes. A row
// write can access up to four different slice addresses on the same edge.
module k64_skew_plane #(
    parameter int MACROS = 4,
    parameter int GROUPS = 4,
    parameter int BASE_PAIR = 0,
    parameter bit REORDER = 1
) (
    input  wire clk, write, wr_column, wr_w4, wr_high,
    input  wire [1:0] wr_slot, wr_step, wr_row_enable,
    input  wire [3:0] wr_index,
    input  wire [7:0] wr_col_enable,
    input  wire [255:0] wr_data,
    input  wire read,
    input  wire [1:0] rd_slot, rd_slice, rd_group,
    input  wire [2*GROUPS-1:0] capture_clk,
    input  wire [1:0] rd_slice_q,
    output wire [8*MACROS*16*GROUPS-1:0] assembled
);
    localparam int INDEX_W = $clog2(MACROS);
    localparam int WORD = 16 * MACROS;
    wire row_in_plane = 5'(wr_index) >= 5'(BASE_PAIR) && 5'(wr_index) < 5'(BASE_PAIR + MACROS*GROUPS);
    wire [3:0] local_pair = wr_index - 4'(BASE_PAIR);
    wire [1:0] row_group = 2'(local_pair >> INDEX_W);
    wire [1:0] column_slice = wr_index[1:0];
    wire [1:0] work_group = wr_column ? wr_step : row_group;
    wire plane_read = read && 3'(rd_group) < 3'(GROUPS);
    wire plane_write = write && (wr_column ? 3'(wr_step) < 3'(GROUPS) : row_in_plane);
    wire [7:0] wmask = !wr_w4 ? 8'hff : wr_high ? 8'hf0 : 8'h0f;

    for (genvar bank = 0; bank < 8; bank = bank + 1) begin : g_bank
        wire [WORD-1:0] q, ordered_q;
        for (genvar m = 0; m < MACROS; m = m + 1) begin : g_macro
            wire [1:0] row_slice = MACROS == 2 ? {wr_step[0], local_pair[0] ^ 1'(m)} : local_pair[1:0] ^ 2'(m);
            wire row_macro = MACROS != 8 || local_pair[2] == (m >= 4);
            wire [1:0] work_slice = wr_column ? column_slice : row_slice;
            wire col_write = wr_column && wr_col_enable[bank];
            wire macro_write = plane_write && (wr_column ? col_write : row_macro);
            wire [3:0] col_pair = 4'(BASE_PAIR) + (4'(wr_step) << INDEX_W) + 4'(INDEX_W'(m) ^ INDEX_W'(column_slice));
            wire [15:0] col_bytes = wr_data[16*col_pair +: 16];
            wire [7:0] row_byte = wr_data[(8*bank + 64*row_slice) +: 8];
            wire [15:0] chosen = wr_column ? col_bytes : {row_byte, row_byte};
            wire [15:0] d = wr_w4 ? {{2{chosen[11:8]}}, {2{chosen[3:0]}}} : chosen;
            wire [15:0] wen_n = ~{
                (wr_column || wr_row_enable[1]) ? wmask : 8'h00,
                (wr_column || wr_row_enable[0]) ? wmask : 8'h00
            };
            wire [6:0] address = macro_write ? {1'b0, wr_slot, work_slice, work_group} :
                                              {1'b0, rd_slot, rd_slice, rd_group};
`ifdef ARM_UD_MODEL
            RAMSP128X16 u_ram
`else
            RAMSP128X16_beh u_ram
`endif
            (.Q(q[16*m +: 16]), .CLK(clk), .CEN(!(plane_read || macro_write)), .WEN(wen_n),
             .A(address), .D(d), .EMA(3'b010), .EMAW(2'b00), .GWEN(!macro_write), .RET1N(1'b1));
            wire [INDEX_W-1:0] src = INDEX_W'(m) ^ INDEX_W'(rd_slice_q);
            assign ordered_q[16*m +: 16] = REORDER ? q[16*src +: 16] : q[16*m +: 16];
        end
        for (genvar g = 0; g < GROUPS; g = g + 1) begin : g_capture
            reg [WORD-1:0] group_data;
            always @(posedge capture_clk[2*g+bank/4]) group_data <= ordered_q;
            assign assembled[WORD*(bank*GROUPS+g) +: WORD] = group_data;
        end
    end
endmodule
`default_nettype wire
