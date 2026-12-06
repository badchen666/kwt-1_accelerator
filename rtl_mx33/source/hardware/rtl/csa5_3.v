module csa5_3 (
    input  wire a,
    input  wire b,
    input  wire c,
    input  wire d,
    input  wire e,
    output wire sum,
    output wire carry0,
    output wire carry1
);

assign sum = a ^ b ^ c ^ d ^ e;

assign carry0 = (a & b) | (a & c) | (a & d) | (a & e) |
                (b & c) | (b & d) | (b & e) |
                (c & d) | (c & e) |
                (d & e);

assign carry1 = (a & b & c & d) | (a & b & c & e) |
                (a & b & d & e) | (a & c & d & e) |
                (b & c & d & e);

endmodule
