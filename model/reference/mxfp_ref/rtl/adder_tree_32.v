module adder_tree_32 (
    input clk,
    input [32*17-1:0] data_in, // 32 inputs, each 17 bits (signed Q2.14 format)
    output signed [21:0] sum_out // Output is 22 bits to accommodate the sum of 32 signed Q2.14 values
);

wire signed [16:0] op_a [15:0]; // 32 inputs, each 17 bits (including sign bit)
wire signed [16:0] op_b [15:0];

wire signed [17:0] sum_l0 [15:0]; // Level 0 sums (18 bits)
wire signed [18:0] sum_l1 [7:0];  // Level 1 sums (19 bits)
wire signed [19:0] sum_l2 [3:0];  // Level 2 sums (20 bits)
wire signed [20:0] sum_l3 [1:0];  // Level 3 sums (21 bits)
wire signed [21:0] sum_l4;        // Final sum (22 bits)

reg signed [18:0] sum_l1_reg [7:0]; // Pipeline registers for level 1 sums

integer k;
genvar i;
// Unpack the input data into arrays of 17-bit signed values
generate
    for(i = 0; i < 16; i = i + 1) begin: gen_unpack
        assign op_a[i] = data_in[(2*i)  *17 +: 17];
        assign op_b[i] = data_in[(2*i+1)*17 +: 17];
    end
endgenerate

// Level 0: pairwise add with sign extension
generate
    for (i = 0; i < 16; i = i + 1) begin : gen_l0
        assign sum_l0[i] = {op_a[i][16], op_a[i]} + {op_b[i][16], op_b[i]};
    end
endgenerate

// Level 1
generate
    for (i = 0; i < 8; i = i + 1) begin : gen_l1
        assign sum_l1[i] = {sum_l0[2*i][17], sum_l0[2*i]} + {sum_l0[2*i+1][17], sum_l0[2*i+1]};
    end
endgenerate

//
always @(posedge clk) begin
    for(k = 0; k < 8; k = k + 1) begin
        sum_l1_reg[k] <= sum_l1[k];
    end
end
// Level 2
generate
    for (i = 0; i < 4; i = i + 1) begin : gen_l2
        assign sum_l2[i] = {sum_l1_reg[2*i][18], sum_l1_reg[2*i]} + {sum_l1_reg[2*i+1][18], sum_l1_reg[2*i+1]};
    end
endgenerate

// Level 3
generate
    for (i = 0; i < 2; i = i + 1) begin : gen_l3
        assign sum_l3[i] = {sum_l2[2*i][19], sum_l2[2*i]} + {sum_l2[2*i+1][19], sum_l2[2*i+1]};
    end
endgenerate

// Level 4
assign sum_l4 = {sum_l3[0][20], sum_l3[0]} + {sum_l3[1][20], sum_l3[1]};
assign sum_out = sum_l4;

endmodule
