// Select the E8M0 scale for one UQ1.15 probability Block maximum.
module softmax_probability_scale (
    input  wire [15:0] block_maximum,
    output reg  [7:0]  scale
);
    integer index;
    reg found;
    reg [25:0] maximum_scaled;
    reg [25:0] threshold;
    always @* begin
        scale = 8'd127;
        found = 1'b0;
        maximum_scaled = {10'd0, block_maximum} << 9;
        threshold = 26'd0;
        if (block_maximum != 0) begin
            for (index = 0; index < 17; index = index + 1) begin
                threshold = 26'd448 << index;
                if (!found && maximum_scaled <= threshold) begin
                    scale = 8'd103 + index[7:0];
                    found = 1'b1;
                end
            end
        end
    end
endmodule
