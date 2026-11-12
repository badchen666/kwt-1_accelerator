// Canonical W3 three-cycle 32-input CSA tree with 4/2/2 registered rows.
module wallace_adder_tree (
    input               clk,
    input               stage0_en,
    input               stage1_en,
    input               stage2_en,
    input  [32*17-1:0]  data_in,
    output [22:0]        sum_out,
    output [22:0]        carry_out
);
wire tree0_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_tree0_clk_gate (
    .clk(clk),.rst_n(1'b1),.test_en(1'b0),.wake(stage0_en),
    .gclk(tree0_clk),.clock_enabled());
wire tree1_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_tree1_clk_gate (
    .clk(clk),.rst_n(1'b1),.test_en(1'b0),.wake(stage1_en),
    .gclk(tree1_clk),.clock_enabled());
wire tree2_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_tree2_clk_gate (
    .clk(clk),.rst_n(1'b1),.test_en(1'b0),.wake(stage2_en),
    .gclk(tree2_clk),.clock_enabled());
localparam IN_W = 17;
localparam ACC_W = 23;
wire [ACC_W-1:0] in_ext [0:31];
genvar i;
generate
    for (i = 0; i < 32; i = i + 1) begin : gen_unpack
        wire signed [IN_W-1:0] in_word;
        assign in_word = data_in[i*IN_W +: IN_W];
        assign in_ext[i] = {{(ACC_W-IN_W){in_word[IN_W-1]}}, in_word};
    end
endgenerate

// Stage 0: 32 -> 22 -> 15 -> 10 -> 7 -> 5 -> 4 rows.
wire [ACC_W-1:0] a [0:21];
wire [ACC_W-1:0] b [0:14];
wire [ACC_W-1:0] c [0:9];
wire [ACC_W-1:0] d [0:6];
wire [ACC_W-1:0] e [0:4];
wire [ACC_W-1:0] f [0:3];
reg  [ACC_W-1:0] s0_reg [0:3];
generate
    for (i = 0; i < 10; i = i + 1) begin : ga
        csa3_2_bus #(.WIDTH(ACC_W)) u (.a(in_ext[3*i]), .b(in_ext[3*i+1]),
            .c(in_ext[3*i+2]), .sum(a[2*i]), .carry(a[2*i+1]));
    end
endgenerate
assign a[20]=in_ext[30]; assign a[21]=in_ext[31];
generate
    for (i = 0; i < 7; i = i + 1) begin : gb
        csa3_2_bus #(.WIDTH(ACC_W)) u (.a(a[3*i]), .b(a[3*i+1]), .c(a[3*i+2]),
            .sum(b[2*i]), .carry(b[2*i+1]));
    end
endgenerate
assign b[14]=a[21];
generate
    for (i = 0; i < 5; i = i + 1) begin : gc
        csa3_2_bus #(.WIDTH(ACC_W)) u (.a(b[3*i]), .b(b[3*i+1]), .c(b[3*i+2]),
            .sum(c[2*i]), .carry(c[2*i+1]));
    end
    for (i = 0; i < 3; i = i + 1) begin : gd
        csa3_2_bus #(.WIDTH(ACC_W)) u (.a(c[3*i]), .b(c[3*i+1]), .c(c[3*i+2]),
            .sum(d[2*i]), .carry(d[2*i+1]));
    end
endgenerate
assign d[6]=c[9];
csa3_2_bus #(.WIDTH(ACC_W)) u_e0 (.a(d[0]),.b(d[1]),.c(d[2]),.sum(e[0]),.carry(e[1]));
csa3_2_bus #(.WIDTH(ACC_W)) u_e1 (.a(d[3]),.b(d[4]),.c(d[5]),.sum(e[2]),.carry(e[3]));
assign e[4]=d[6];
csa3_2_bus #(.WIDTH(ACC_W)) u_f0 (.a(e[0]),.b(e[1]),.c(e[2]),.sum(f[0]),.carry(f[1]));
assign f[2]=e[3]; assign f[3]=e[4];
integer k;
always @(posedge tree0_clk) begin
    if (stage0_en)
        for (k=0;k<4;k=k+1) s0_reg[k] <= f[k];
end

// Stage 1: 4 -> 3 -> 2 rows.
wire [ACC_W-1:0] g_sum, g_carry, s1_sum, s1_carry;
reg [ACC_W-1:0] s1_sum_reg, s1_carry_reg;
csa3_2_bus #(.WIDTH(ACC_W)) u_g (.a(s0_reg[0]),.b(s0_reg[1]),.c(s0_reg[2]),
    .sum(g_sum),.carry(g_carry));
csa3_2_bus #(.WIDTH(ACC_W)) u_h (.a(g_sum),.b(g_carry),.c(s0_reg[3]),
    .sum(s1_sum),.carry(s1_carry));
always @(posedge tree1_clk) begin
    if (stage1_en) begin
        s1_sum_reg <= s1_sum;
        s1_carry_reg <= s1_carry;
    end
end

// Stage 2 delay boundary.
reg [ACC_W-1:0] out_sum_reg, out_carry_reg;
always @(posedge tree2_clk) begin
    if (stage2_en) begin
        out_sum_reg <= s1_sum_reg;
        out_carry_reg <= s1_carry_reg;
    end
end
assign sum_out=out_sum_reg;
assign carry_out=out_carry_reg;
endmodule
