// Two parallel restoring dividers: RNE(2^53/denominator), visible in 55 cycles.
module softmax_reciprocal_u53_x4 (
    input wire clk, input wire rst_n, input wire start_valid,
    input wire [1:0] start_row_valid, input wire [43:0] start_denominators,
    output reg busy, output reg done_valid, output reg [77:0] done_reciprocals,
    output reg error
);
    localparam IDLE = 1'b0, DIVIDE = 1'b1;
    reg state;
    reg [5:0] bit_index;
    reg [1:0] row_valid;
    reg [21:0] denominators [0:1];
    reg [74:0] remainders [0:1],completed_remainders [0:1];
    reg [53:0] quotients [0:1],completed_quotients [0:1],rounded [0:1];
    integer row;
    always @* for (row = 0; row < 2; row = row + 1) begin
        completed_remainders[row] = remainders[row];
        completed_quotients[row] = quotients[row];
        if (state == DIVIDE && bit_index == 0 && row_valid[row] &&
            remainders[row] >= {53'd0,denominators[row]}) begin
            completed_remainders[row] = remainders[row] - {53'd0,denominators[row]};
            completed_quotients[row][0] = 1;
        end
        rounded[row] = completed_quotients[row] +
            ((({completed_remainders[row][73:0],1'b0} > {53'd0,denominators[row]}) ||
              ({completed_remainders[row][73:0],1'b0} == {53'd0,denominators[row]} &&
               completed_quotients[row][0])) ? 54'd1 : 54'd0);
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE; bit_index <= 0; row_valid <= 0; busy <= 0;
            done_valid <= 0; done_reciprocals <= 0; error <= 0;
            for (row = 0; row < 2; row = row + 1) begin
                denominators[row] <= 0; remainders[row] <= 0; quotients[row] <= 0;
            end
        end else begin
            done_valid <= 0;
            case (state)
                IDLE: if (start_valid) begin
                    busy <= 1; error <= 0; state <= DIVIDE; bit_index <= 53;
                    row_valid <= start_row_valid;
                    for (row = 0; row < 2; row = row + 1) begin
                        denominators[row] <= start_denominators[row*22 +: 22];
                        remainders[row] <= 75'h20_0000_0000_0000;
                        quotients[row] <= 0;
                        if (start_row_valid[row] &&
                            (start_denominators[row*22 +: 22] < 32768 ||
                             start_denominators[row*22 +: 22] > 3244032)) error <= 1;
                    end
                end
                DIVIDE: begin
                    for (row = 0; row < 2; row = row + 1)
                        if (row_valid[row] && remainders[row] >= ({53'd0,denominators[row]} << bit_index)) begin
                            remainders[row] <= remainders[row] - ({53'd0,denominators[row]} << bit_index);
                            quotients[row][bit_index] <= 1;
                        end
                    if (bit_index == 0) begin
                        for (row = 0; row < 2; row = row + 1) begin
                            if (row_valid[row]) begin
                                done_reciprocals[row*39 +: 39] <= rounded[row][38:0];
                                if ((|rounded[row][53:39]) || rounded[row] == 0) error <= 1;
                            end else done_reciprocals[row*39 +: 39] <= 0;
                        end
                        busy <= 0; done_valid <= 1; state <= IDLE;
                    end else bit_index <= bit_index - 1'b1;
                end
            endcase
        end
    end
endmodule
