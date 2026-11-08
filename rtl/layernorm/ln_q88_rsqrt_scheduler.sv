// Four-row request scheduler and per-slot S/R context for the shared LUT.
// The LUT has fixed three-cycle latency and II=1; slot/row tags travel beside it.
module ln_q88_rsqrt_scheduler (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         stat_done_valid,
    input  wire [1:0]   stat_done_slot,
    input  wire [87:0]  stat_context_s,
    input  wire [175:0] stat_context_v,
    input  wire [3:0]   stat_context_constant,
    input  wire [11:0]  stat_context_error,

    output reg          group_r_done_valid,
    output reg  [1:0]   group_r_done_slot,

    input  wire [1:0]   norm_context_slot,
    output wire [87:0]  norm_context_s,
    output wire [71:0]  norm_context_r,
    output wire [3:0]   norm_context_constant,
    output wire [11:0]  norm_context_error,

    output reg          protocol_error,
    output wire         busy,
    output reg  [31:0]  request_count,
    output reg  [31:0]  queued_cycle_count
);
    reg signed [21:0] s_ctx [0:3][0:3];
    reg        [43:0] v_ctx [0:3][0:3];
    reg        [17:0] r_ctx [0:3][0:3];
    reg        [3:0]  constant_ctx [0:3];
    reg        [11:0] error_ctx [0:3];
    reg        [3:0]  r_seen [0:3];
    reg        [3:0]  pending;

    reg        request_active;
    reg [1:0]  request_slot;
    reg [1:0]  request_row;

    reg [1:0] selected_slot;
    always @* begin
        selected_slot = 0;
        if (pending[0]) selected_slot = 0;
        else if (pending[1]) selected_slot = 1;
        else if (pending[2]) selected_slot = 2;
        else if (pending[3]) selected_slot = 3;
    end
    wire lut_start = request_active || (pending != 0);
    wire [1:0] lut_slot = request_active ? request_slot : selected_slot;
    wire [1:0] lut_row = request_active ? request_row : 2'd0;
    wire [43:0] lut_variance = v_ctx[lut_slot][lut_row];
    wire lut_constant = constant_ctx[lut_slot][lut_row];
    wire lut_done;
    wire [17:0] lut_reciprocal;
    wire lut_range_error;

    ln_q88_rsqrt_lut lut (
        .clk(clk), .rst_n(rst_n), .start(lut_start), .variance(lut_variance),
        .constant_row(lut_constant), .done(lut_done),
        .reciprocal(lut_reciprocal), .range_error(lut_range_error)
    );

    reg       tag_valid0, tag_valid1, tag_valid2;
    reg [1:0] tag_slot0, tag_slot1, tag_slot2;
    reg [1:0] tag_row0, tag_row1, tag_row2;

    genvar context_row;
    generate
        for (context_row = 0; context_row < 4; context_row = context_row + 1) begin : g_norm_context
            assign norm_context_s[context_row*22 +: 22] = s_ctx[norm_context_slot][context_row];
            assign norm_context_r[context_row*18 +: 18] = r_ctx[norm_context_slot][context_row];
        end
    endgenerate
    assign norm_context_constant = constant_ctx[norm_context_slot];
    assign norm_context_error = error_ctx[norm_context_slot];
    assign busy = request_active || (pending != 0) || tag_valid0 || tag_valid1 ||
                  tag_valid2 || lut_done || group_r_done_valid;

    integer slot_index;
    integer row_index;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 0;
            request_active <= 0;
            request_slot <= 0;
            request_row <= 0;
            group_r_done_valid <= 0;
            group_r_done_slot <= 0;
            tag_valid0 <= 0;
            tag_valid1 <= 0;
            tag_valid2 <= 0;
            tag_slot0 <= 0;
            tag_slot1 <= 0;
            tag_slot2 <= 0;
            tag_row0 <= 0;
            tag_row1 <= 0;
            tag_row2 <= 0;
            protocol_error <= 0;
            request_count <= 0;
            queued_cycle_count <= 0;
            for (slot_index = 0; slot_index < 4; slot_index = slot_index + 1) begin
                constant_ctx[slot_index] <= 0;
                error_ctx[slot_index] <= 0;
                r_seen[slot_index] <= 0;
                for (row_index = 0; row_index < 4; row_index = row_index + 1) begin
                    s_ctx[slot_index][row_index] <= 0;
                    v_ctx[slot_index][row_index] <= 0;
                    r_ctx[slot_index][row_index] <= 0;
                end
            end
        end else begin
            group_r_done_valid <= 0;
            tag_valid0 <= lut_start;
            tag_slot0 <= lut_slot;
            tag_row0 <= lut_row;
            tag_valid1 <= tag_valid0;
            tag_slot1 <= tag_slot0;
            tag_row1 <= tag_row0;
            tag_valid2 <= tag_valid1;
            tag_slot2 <= tag_slot1;
            tag_row2 <= tag_row1;

            if (lut_start) begin
                request_count <= request_count + 1'b1;
                if (!request_active) begin
                    if (!pending[selected_slot])
                        protocol_error <= 1;
                    pending[selected_slot] <= 0;
                    request_active <= 1;
                    request_slot <= selected_slot;
                    request_row <= 1;
                end else if (request_row == 3) begin
                    request_active <= 0;
                    request_row <= 0;
                end else begin
                    request_row <= request_row + 1'b1;
                end
            end
            if (request_active && (pending != 0))
                queued_cycle_count <= queued_cycle_count + 1'b1;

            if (stat_done_valid) begin
                if (pending[stat_done_slot] ||
                    (request_active && request_slot == stat_done_slot)) begin
                    protocol_error <= 1;
                end else begin
                    pending[stat_done_slot] <= 1;
                    constant_ctx[stat_done_slot] <= stat_context_constant;
                    error_ctx[stat_done_slot] <= stat_context_error;
                    r_seen[stat_done_slot] <= 0;
                    for (row_index = 0; row_index < 4; row_index = row_index + 1) begin
                        s_ctx[stat_done_slot][row_index] <=
                            stat_context_s[row_index*22 +: 22];
                        v_ctx[stat_done_slot][row_index] <=
                            stat_context_v[row_index*44 +: 44];
                    end
                end
            end

            if (lut_done) begin
                if (!tag_valid2) begin
                    protocol_error <= 1;
                end else begin
                    r_ctx[tag_slot2][tag_row2] <= lut_reciprocal;
                    r_seen[tag_slot2][tag_row2] <= 1'b1;
                    if (lut_range_error)
                        error_ctx[tag_slot2][tag_row2*3 +: 3] <= 3'd5;
                    if ((r_seen[tag_slot2] | (4'b0001 << tag_row2)) == 4'b1111) begin
                        group_r_done_valid <= 1;
                        group_r_done_slot <= tag_slot2;
                    end
                end
            end
        end
    end
endmodule
