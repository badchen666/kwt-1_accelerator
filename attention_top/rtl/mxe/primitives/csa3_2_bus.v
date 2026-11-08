module csa3_2_bus #(
    parameter WIDTH = 23
) (
    input  wire [WIDTH-1:0] a,
    input  wire [WIDTH-1:0] b,
    input  wire [WIDTH-1:0] c,
    output wire [WIDTH-1:0] sum,
    output wire [WIDTH-1:0] carry
);

wire [WIDTH-1:0] carry_raw;

genvar i;
generate
    for (i = 0; i < WIDTH; i = i + 1) begin: gen_csa3_2
        csa3_2 u_csa3_2 (
            .a     (a[i]),
            .b     (b[i]),
            .c     (c[i]),
            .sum   (sum[i]),
            .carry (carry_raw[i])
        );
    end
endgenerate

assign carry = {carry_raw[WIDTH-2:0], 1'b0};

endmodule
