// Four parallel restoring dividers: RNE(2^53/denominator), visible in 55 cycles.
// Bit 0 and RNE are folded into the final divide cycle.
module softmax_reciprocal_u53_x4 (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start_valid,
    input  wire [3:0]   start_row_valid,
    input  wire [87:0]  start_denominators,
    output reg          busy,
    output reg          done_valid,
    output reg  [155:0] done_reciprocals,
    output reg          error
);
    localparam IDLE = 2'd0, DIVIDE = 2'd1;
    reg [1:0] state;
    reg [5:0] bit_index;
    reg [3:0] row_valid;
    reg [21:0] denominators [0:3];
    reg [74:0] remainders [0:3];
    reg [53:0] quotients [0:3];
    reg [74:0] completed_remainders [0:3];
    reg [53:0] completed_quotients [0:3];
    reg [53:0] rounded [0:3];
    integer row;
    always @* begin
        for (row = 0; row < 4; row = row + 1) begin
            completed_remainders[row] = remainders[row];
            completed_quotients[row] = quotients[row];
            // Fold bit 0 and RNE into the last divide cycle. The registered
            // result is therefore visible exactly 55 cycles after start.
            if (state == DIVIDE && bit_index == 0 && row_valid[row] &&
                remainders[row] >= {53'd0, denominators[row]}) begin
                completed_remainders[row] = remainders[row] - {53'd0, denominators[row]};
                completed_quotients[row][0] = 1'b1;
            end
            rounded[row] = completed_quotients[row] +
                ((({completed_remainders[row][73:0], 1'b0} > {53'd0, denominators[row]}) ||
                  ({completed_remainders[row][73:0], 1'b0} == {53'd0, denominators[row]} &&
                   completed_quotients[row][0])) ? 54'd1 : 54'd0);
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            bit_index <= 6'd0;
            row_valid <= 4'd0;
            busy <= 1'b0;
            done_valid <= 1'b0;
            done_reciprocals <= 156'd0;
            error <= 1'b0;
            for (row = 0; row < 4; row = row + 1) begin
                denominators[row] <= 22'd0;
                remainders[row] <= 75'd0;
                quotients[row] <= 54'd0;
            end
        end else begin
            done_valid <= 1'b0;
            case (state)
                IDLE: begin
                    if (start_valid) begin
                        busy <= 1'b1;
                        error <= 1'b0;
                        state <= DIVIDE;
                        bit_index <= 6'd53;
                        row_valid <= start_row_valid;
                        for (row = 0; row < 4; row = row + 1) begin
                            denominators[row] <= start_denominators[row*22 +: 22];
                            remainders[row] <= 75'h20_0000_0000_0000; // 2^53
                            quotients[row] <= 54'd0;
                            if (start_row_valid[row] &&
                                (start_denominators[row*22 +: 22] < 22'd32768 ||
                                 start_denominators[row*22 +: 22] > 22'd3244032))
                                error <= 1'b1;
                        end
                    end
                end
                DIVIDE: begin
                    for (row = 0; row < 4; row = row + 1) begin
                        if (row_valid[row] &&
                            (remainders[row] >= ({53'd0, denominators[row]} << bit_index))) begin
                            remainders[row] <= remainders[row] - ({53'd0, denominators[row]} << bit_index);
                            quotients[row][bit_index] <= 1'b1;
                        end
                    end
                    if (bit_index == 0) begin
                        for (row = 0; row < 4; row = row + 1) begin
                            if (row_valid[row]) begin
                                done_reciprocals[row*39 +: 39] <= rounded[row][38:0];
                                if ((|rounded[row][53:39]) || rounded[row] == 0)
                                    error <= 1'b1;
                            end else begin
                                done_reciprocals[row*39 +: 39] <= 39'd0;
                            end
                        end
                        busy <= 1'b0;
                        done_valid <= 1'b1;
                        state <= IDLE;
                    end else begin
                        bit_index <= bit_index - 1'b1;
                    end
                end
                default: begin
                    state <= IDLE;
                    busy <= 1'b0;
                end
            endcase
        end
    end
endmodule
