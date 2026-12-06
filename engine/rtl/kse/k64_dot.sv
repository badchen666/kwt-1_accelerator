`default_nettype none
// Static weights use 64 E2M1 x signed INT8 products. Attention uses the
// lower 32 lanes with signed INT8 weights and signed/unsigned activations.
// The channel scale is folded into the downstream bias and requantization.
module k64_dot (
    input  wire clk, rst_n,
    input  wire in_valid, in_last, in_mx4, in_unsigned,
    input  wire [255:0] a,
    input  wire [511:0] a_mx4,
    input  wire [639:0] a_three,
    input  wire [255:0] b_int, b_mx4,
    output reg out_valid,
    output reg [23:0] out_acc
);
    function automatic signed [11:0] e2m1_product(
        input signed [7:0] value,
        input signed [9:0] triple,
        input [3:0] code
    );
        reg signed [11:0] x, three_x, y;
        begin
            x = {{4{value[7]}}, value};
            three_x = {{2{triple[9]}}, triple};
            case (code[2:0])
                3'd0: y = 0;
                3'd1: y = x;
                3'd2: y = x <<< 1;
                3'd3: y = three_x;
                3'd4: y = x <<< 2;
                3'd5: y = three_x <<< 1;
                3'd6: y = x <<< 3;
                3'd7: y = three_x <<< 2;
            endcase
            e2m1_product = code[3] ? -y : y;
        end
    endfunction

    reg [3:0] valid_stage, last_stage;
    reg signed [15:0] prod_q [0:63];
    reg signed [17:0] sum4_q [0:15];
    reg signed [19:0] sum16_q [0:3];
    reg signed [23:0] block_q, accumulated;
    wire signed [23:0] p0 = {{4{sum16_q[0][19]}}, sum16_q[0]};
    wire signed [23:0] p1 = {{4{sum16_q[1][19]}}, sum16_q[1]};
    wire signed [23:0] p2 = {{4{sum16_q[2][19]}}, sum16_q[2]};
    wire signed [23:0] p3 = {{4{sum16_q[3][19]}}, sum16_q[3]};
    wire signed [23:0] next_sum = accumulated + block_q;

    // The valid and last pipelines keep running on the parent clock.
    wire [5:0] stage_enable = {rst_n && valid_stage[3] && last_stage[3],
                              !rst_n || valid_stage[3], rst_n && valid_stage[2],
                              valid_stage[1], valid_stage[0], in_valid};
    wire [5:0] stage_clk;
    for (genvar stage = 0; stage < 6; stage = stage + 1) begin : g_stage
        k64_icg u_gate (.clk(clk), .enable(stage_enable[stage]), .gclk(stage_clk[stage]));
    end

    for (genvar i = 0; i < 64; i = i + 1) begin : g_product
        wire signed [11:0] mx = e2m1_product($signed(a_mx4[8*i +: 8]), $signed(a_three[10*i +: 10]), b_mx4[4*i +: 4]);
        if (i < 32) begin : g_attention
            wire signed [8:0] int_a = $signed({!in_unsigned && a[8*i+7], a[8*i +: 8]});
            wire signed [7:0] int_b = $signed(b_int[8*i +: 8]);
            wire signed [16:0] int_p = int_a * int_b;
            always @(posedge stage_clk[0])
                prod_q[i] <= in_mx4 ? {{4{mx[11]}}, mx} : int_p[15:0];
        end else begin : g_mx4
            always @(posedge stage_clk[0]) prod_q[i] <= in_mx4 ? {{4{mx[11]}}, mx} : 16'd0;
        end
    end
    for (genvar i = 0; i < 16; i = i + 1) begin : g_sum4
        wire signed [17:0] a0 = prod_q[4*i];
        wire signed [17:0] a1 = prod_q[4*i+1];
        wire signed [17:0] a2 = prod_q[4*i+2];
        wire signed [17:0] a3 = prod_q[4*i+3];
        always @(posedge stage_clk[1]) sum4_q[i] <= (a0 + a1) + (a2 + a3);
    end
    for (genvar i = 0; i < 4; i = i + 1) begin : g_sum16
        wire signed [19:0] a0 = sum4_q[4*i];
        wire signed [19:0] a1 = sum4_q[4*i+1];
        wire signed [19:0] a2 = sum4_q[4*i+2];
        wire signed [19:0] a3 = sum4_q[4*i+3];
        always @(posedge stage_clk[2]) sum16_q[i] <= (a0 + a1) + (a2 + a3);
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            valid_stage <= 0;
            last_stage <= 0;
            out_valid <= 0;
        end else begin
            valid_stage <= {valid_stage[2:0], in_valid};
            last_stage <= {last_stage[2:0], in_last};
            out_valid <= valid_stage[3] && last_stage[3];
        end
    end

    always @(posedge stage_clk[3]) block_q <= (p0 + p1) + (p2 + p3);
    always @(posedge stage_clk[4]) begin
        if (!rst_n || last_stage[3]) accumulated <= 0;
        else accumulated <= next_sum;
    end
    always @(posedge stage_clk[5]) out_acc <= next_sum;
endmodule
`default_nettype wire

`default_nettype none
module k64_icg (input wire clk, enable, output wire gclk);
`ifdef SYNTHESIS
    CLKLANAQV4_12TR40 u_cell (.CK(clk), .E(enable), .TE(1'b0), .Q(gclk));
`else
    reg enable_latched;
    always_latch if (!clk) enable_latched = enable;
    assign gclk = clk && enable_latched;
`endif
endmodule
`default_nettype wire
