// LN64-Q88-ONLINE-D64-4CTX-v2 online S/Q and variance engine.
// Eight signed Q8.8 lanes are accumulated only on x_accept.  The final entry
// bypasses the accumulator registers so S/Q/D/V include that entry immediately.
module ln_q88_online_stats (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         x_accept,
    input  wire [6:0]   x_addr,       // {slot[1:0], pair[4:0]}
    input  wire [127:0] x_data,

    input  wire         stat_req_valid,
    output wire         stat_req_ready,
    input  wire [1:0]   stat_req_slot,
    output reg          stat_done_valid,
    output reg  [1:0]   stat_done_slot,

    // Selected saved context: four rows packed from low to high bits.
    input  wire [1:0]   stat_context_slot,
    output reg  [87:0]  stat_context_s,     // 4 x signed S22.F8
    output reg  [147:0] stat_context_q,     // 4 x U37.F16
    output reg  [171:0] stat_context_d,     // 4 x U43.F28
    output reg  [175:0] stat_context_v,     // 4 x U44.F28
    output reg  [3:0]   stat_context_constant,
    output reg  [11:0]  stat_context_error, // 4 x three-bit error code

    output reg          protocol_error,
    output wire         busy
);
    localparam [2:0] ERR_OK      = 3'd0;
    localparam [2:0] ERR_INTERNAL= 3'd6;

    reg signed [21:0] sum_acc    [0:3][0:3];
    reg        [36:0] square_acc [0:3][0:3];
    reg signed [21:0] sum_ctx    [0:3][0:3];
    reg        [36:0] square_ctx [0:3][0:3];
    reg        [42:0] d_ctx      [0:3][0:3];
    reg        [43:0] v_ctx      [0:3][0:3];
    reg        [3:0]  constant_ctx [0:3];
    reg        [11:0] error_ctx    [0:3];
    reg        [4:0]  expected_pair [0:3];

    reg signed [15:0] lane_value  [0:7];
    reg signed [31:0] lane_square [0:7];
    reg signed [21:0] pair_sum    [0:3];
    reg        [36:0] pair_square [0:3];
    reg signed [21:0] final_s     [0:3];
    reg        [36:0] final_q     [0:3];
    reg signed [43:0] final_s_square [0:3];
    reg        [42:0] shifted_q      [0:3];
    reg signed [44:0] variance_middle[0:3];
    reg        [42:0] final_d     [0:3];
    reg        [43:0] final_v     [0:3];
    reg        [3:0]  final_constant;
    reg        [11:0] final_error;

    integer comb_row;
    always @* begin
        for (comb_row = 0; comb_row < 4; comb_row = comb_row + 1) begin
            lane_value[comb_row*2] = $signed(x_data[comb_row*32 +: 16]);
            lane_value[comb_row*2+1] = $signed(x_data[comb_row*32+16 +: 16]);
            lane_square[comb_row*2] = lane_value[comb_row*2] * lane_value[comb_row*2];
            lane_square[comb_row*2+1] = lane_value[comb_row*2+1] * lane_value[comb_row*2+1];

            pair_sum[comb_row] =
                {{6{x_data[comb_row*32+15]}}, x_data[comb_row*32 +: 16]} +
                {{6{x_data[comb_row*32+31]}}, x_data[comb_row*32+16 +: 16]};
            pair_square[comb_row] =
                {5'd0, lane_square[comb_row*2][31:0]} +
                {5'd0, lane_square[comb_row*2+1][31:0]};

            if (x_addr[4:0] == 0) begin
                final_s[comb_row] = pair_sum[comb_row];
                final_q[comb_row] = pair_square[comb_row];
            end else begin
                final_s[comb_row] = sum_acc[x_addr[6:5]][comb_row] + pair_sum[comb_row];
                final_q[comb_row] = square_acc[x_addr[6:5]][comb_row] + pair_square[comb_row];
            end
            final_s_square[comb_row] = final_s[comb_row] * final_s[comb_row];
            shifted_q[comb_row] = {final_q[comb_row], 6'd0};
            variance_middle[comb_row] =
                $signed({2'b00, shifted_q[comb_row]}) -
                $signed({1'b0, final_s_square[comb_row]});

            // A negative value or bit 43 set cannot be represented by U43.F28.
            if (variance_middle[comb_row][44] || variance_middle[comb_row][43]) begin
                final_d[comb_row] = 43'd0;
                final_v[comb_row] = 44'd0;
                final_constant[comb_row] = 1'b0;
                final_error[comb_row*3 +: 3] = ERR_INTERNAL;
            end else begin
                final_d[comb_row] = variance_middle[comb_row][42:0];
                final_v[comb_row] = {1'b0, variance_middle[comb_row][42:0]} + 44'd268;
                final_constant[comb_row] = (variance_middle[comb_row] == 0);
                final_error[comb_row*3 +: 3] = ERR_OK;
            end
        end
    end

    integer context_row;
    always @* begin
        for (context_row = 0; context_row < 4; context_row = context_row + 1) begin
            stat_context_s[context_row*22 +: 22] = sum_ctx[stat_context_slot][context_row];
            stat_context_q[context_row*37 +: 37] = square_ctx[stat_context_slot][context_row];
            stat_context_d[context_row*43 +: 43] = d_ctx[stat_context_slot][context_row];
            stat_context_v[context_row*44 +: 44] = v_ctx[stat_context_slot][context_row];
        end
        stat_context_constant = constant_ctx[stat_context_slot];
        stat_context_error = error_ctx[stat_context_slot];
    end

    // Slot ownership in the scheduler guarantees one outstanding statistics
    // request per slot and prevents a new fill until the previous read is done.
    assign stat_req_ready = 1'b1;
    wire final_x = x_accept && (x_addr[4:0] == 5'd31);
    wire request_ok = stat_req_valid && stat_req_ready &&
                      (stat_req_slot == x_addr[6:5]);
    assign busy = stat_done_valid ||
                  (expected_pair[0] != 0) || (expected_pair[1] != 0) ||
                  (expected_pair[2] != 0) || (expected_pair[3] != 0);

    integer seq_slot;
    integer seq_row;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stat_done_valid <= 1'b0;
            stat_done_slot <= 2'd0;
            protocol_error <= 1'b0;
            for (seq_slot = 0; seq_slot < 4; seq_slot = seq_slot + 1) begin
                expected_pair[seq_slot] <= 5'd0;
                for (seq_row = 0; seq_row < 4; seq_row = seq_row + 1) begin
                    sum_acc[seq_slot][seq_row] <= 22'sd0;
                    square_acc[seq_slot][seq_row] <= 37'd0;
                end
            end
        end else begin
            stat_done_valid <= 1'b0;
            if (x_accept) begin
                if (x_addr[4:0] != expected_pair[x_addr[6:5]]) begin
                    protocol_error <= 1'b1;
                end else if (x_addr[4:0] == 5'd31) begin
                    if (!request_ok) begin
                        protocol_error <= 1'b1;
                    end else begin
                        for (seq_row = 0; seq_row < 4; seq_row = seq_row + 1) begin
                            sum_acc[x_addr[6:5]][seq_row] <= final_s[seq_row];
                            square_acc[x_addr[6:5]][seq_row] <= final_q[seq_row];
                            sum_ctx[x_addr[6:5]][seq_row] <= final_s[seq_row];
                            square_ctx[x_addr[6:5]][seq_row] <= final_q[seq_row];
                            d_ctx[x_addr[6:5]][seq_row] <= final_d[seq_row];
                            v_ctx[x_addr[6:5]][seq_row] <= final_v[seq_row];
                        end
                        constant_ctx[x_addr[6:5]] <= final_constant;
                        error_ctx[x_addr[6:5]] <= final_error;
                        stat_done_valid <= 1'b1;
                        stat_done_slot <= x_addr[6:5];
                    end
                    expected_pair[x_addr[6:5]] <= 5'd0;
                end else begin
                    for (seq_row = 0; seq_row < 4; seq_row = seq_row + 1) begin
                        sum_acc[x_addr[6:5]][seq_row] <= final_s[seq_row];
                        square_acc[x_addr[6:5]][seq_row] <= final_q[seq_row];
                    end
                    expected_pair[x_addr[6:5]] <= expected_pair[x_addr[6:5]] + 1'b1;
                end
            end
        end
    end
endmodule
