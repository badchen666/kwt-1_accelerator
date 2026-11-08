// Unsigned maximum of 32 five-bit exponents. Each result bit filters the
// surviving lanes before the next lower bit is evaluated.
module max32_exp (
    input  [32*5-1:0] exp_in,
    output [4:0]      max_exp_out
);

genvar i;

// d_col[bit][lane] transposes the packed input for the mask-prune network.
wire [31:0] d_col [0:4];
generate
    for (i = 0; i < 32; i = i + 1) begin : g_dcol
        assign d_col[4][i] = exp_in[i*5 + 4];
        assign d_col[3][i] = exp_in[i*5 + 3];
        assign d_col[2][i] = exp_in[i*5 + 2];
        assign d_col[1][i] = exp_in[i*5 + 1];
        assign d_col[0][i] = exp_in[i*5 + 0];
    end
endgenerate

// Balanced presence reduction avoids a single 32-input OR expression.
function any32;
    input [31:0] x;
    reg [15:0] s1;
    reg [7:0]  s2;
    reg [3:0]  s3;
    reg [1:0]  s4;
begin
    s1 = x[31:16] | x[15:0];
    s2 = s1[15:8] | s1[7:0];
    s3 = s2[7:4]  | s2[3:0];
    s4 = s3[3:2]  | s3[1:0];
    any32 = s4[1] | s4[0];
end
endfunction

// alive[b] contains lanes still tied for the maximum after higher bits.
wire [31:0] alive [5:0];
wire [4:0]  bit_set;

assign alive[5] = 32'hFFFF_FFFF;

// Candidate set when the current result bit can be one.
wire [31:0] cand4 = alive[5] & d_col[4];
assign bit_set[4] = any32(cand4);
assign alive[4]   = bit_set[4] ? cand4 : alive[5];

wire [31:0] cand3 = alive[4] & d_col[3];
assign bit_set[3] = any32(cand3);
assign alive[3]   = bit_set[3] ? cand3 : alive[4];

wire [31:0] cand2 = alive[3] & d_col[2];
assign bit_set[2] = any32(cand2);
assign alive[2]   = bit_set[2] ? cand2 : alive[3];

wire [31:0] cand1 = alive[2] & d_col[1];
assign bit_set[1] = any32(cand1);
assign alive[1]   = bit_set[1] ? cand1 : alive[2];

wire [31:0] cand0 = alive[1] & d_col[0];
assign bit_set[0] = any32(cand0);
assign alive[0]   = bit_set[0] ? cand0 : alive[1];

assign max_exp_out = bit_set;

endmodule
