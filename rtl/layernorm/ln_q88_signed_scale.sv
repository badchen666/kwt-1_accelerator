// Select an E8M0 scale for one signed Q8.8 Block maximum (U17.F8).
// Legal nonzero scales are 103..127; zero Blocks use the project scale 127.
module ln_q88_signed_scale (
    input  wire [16:0] block_maximum,
    output reg  [7:0]  scale
);
    integer index;
    reg found;
    reg [32:0] maximum_scaled;
    reg [32:0] threshold;
    always @* begin
        scale = 8'd127;
        found = 1'b0;
        maximum_scaled = {16'd0, block_maximum} << 16;
        threshold = 33'd0;
        if (block_maximum != 0) begin
            for (index = 0; index < 25; index = index + 1) begin
                threshold = 33'd448 << index;
                if (!found && maximum_scaled <= threshold) begin
                    scale = 8'd103 + index[7:0];
                    found = 1'b1;
                end
            end
        end
    end
endmodule
