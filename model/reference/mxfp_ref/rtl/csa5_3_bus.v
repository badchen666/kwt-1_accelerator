module csa5_3_bus #(
    parameter WIDTH = 23
) (
    input  wire [WIDTH-1:0] a,
    input  wire [WIDTH-1:0] b,
    input  wire [WIDTH-1:0] c,
    input  wire [WIDTH-1:0] d,
    input  wire [WIDTH-1:0] e,
    output wire [WIDTH-1:0] sum,
    output wire [WIDTH-1:0] carry0,
    output wire [WIDTH-1:0] carry1
);

wire [WIDTH-1:0] carry0_raw;
wire [WIDTH-1:0] carry1_raw;

genvar i;
generate
    for (i = 0; i < WIDTH; i = i + 1) begin: gen_csa5_3
        csa5_3 u_csa5_3 (
            .a      (a[i]),
            .b      (b[i]),
            .c      (c[i]),
            .d      (d[i]),
            .e      (e[i]),
            .sum    (sum[i]),
            .carry0 (carry0_raw[i]),
            .carry1 (carry1_raw[i])
        );
    end
endgenerate

assign carry0 = {carry0_raw[WIDTH-2:0], 1'b0};
assign carry1 = {carry1_raw[WIDTH-2:0], 1'b0};

endmodule
