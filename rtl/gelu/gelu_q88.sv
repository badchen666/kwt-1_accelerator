// Signed Q8.8 GELU: 513-entry Q20 LUT, integer interpolation and signed RNE.
// Four elastic stages, II=1.  Positive x>=8 bypasses; negative x<=-8 returns 0.
module gelu_q88 (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               s_valid,
    output wire               s_ready,
    input  wire signed [15:0] s_data,
    input  wire        [31:0] s_tag,
    input  wire               s_last,
    output wire               m_valid,
    input  wire               m_ready,
    output reg  signed [15:0] m_data,
    output reg         [31:0] m_tag,
    output reg                m_last,
    output wire               busy
);
    `include "gelu_rom.svh"

    function automatic signed [26:0] rne30_3(input signed [29:0] value);
        reg [29:0] magnitude;
        reg [26:0] quotient;
        begin
            magnitude = value[29] ? (~value + 30'd1) : value;
            quotient = magnitude >> 3;
            if ((magnitude[2:0] > 3'd4) ||
                ((magnitude[2:0] == 3'd4) && quotient[0]))
                quotient = quotient + 27'd1;
            rne30_3 = value[29] ? -$signed(quotient) : $signed(quotient);
        end
    endfunction

    function automatic signed [15:0] rne27_12(input signed [26:0] value);
        reg [26:0] magnitude;
        reg [26:0] quotient;
        begin
            magnitude = value[26] ? (~value + 27'd1) : value;
            quotient = magnitude >> 12;
            if ((magnitude[11:0] > 12'd2048) ||
                ((magnitude[11:0] == 12'd2048) && quotient[0]))
                quotient = quotient + 27'd1;
            rne27_12 = value[26] ? -$signed(quotient[15:0]) : $signed(quotient[15:0]);
        end
    endfunction

    wire signed [15:0] input_x = $signed(s_data);
    wire input_positive_tail = input_x >= 16'sd2048;
    wire input_negative_tail = input_x <= -16'sd2048;
    wire [1:0] input_bypass = input_positive_tail ? 2'd1 :
                              input_negative_tail ? 2'd2 : 2'd0;
    wire signed [16:0] input_offset = {input_x[15], input_x} + 17'sd2048;
    wire [8:0] input_index = (input_bypass == 0) ? input_offset[11:3] : 9'd0;
    wire [2:0] input_fraction = input_offset[2:0];

    reg valid0, valid1, valid2, valid3;
    wire ready3 = !valid3 || m_ready;
    wire ready2 = !valid2 || ready3;
    wire ready1 = !valid1 || ready2;
    wire ready0 = !valid0 || ready1;
    assign s_ready = ready0;
    assign m_valid = valid3;
    assign busy = valid0 || valid1 || valid2 || valid3;

    reg signed [15:0] x0, x1, x2;
    reg [1:0] bypass0, bypass1, bypass2;
    reg [31:0] tag0, tag1, tag2;
    reg last0, last1, last2;
    reg signed [24:0] table0_0, table0_1;
    reg [2:0] fraction0;
    reg signed [29:0] product1;
    reg signed [24:0] table0_2;
    reg signed [26:0] y20_2;

    wire signed [25:0] delta0 = $signed(table0_1) - $signed(table0_0);
    wire signed [26:0] interpolated_y20 =
        $signed({table0_2[24], table0_2}) + rne30_3(product1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid0 <= 1'b0;
            valid1 <= 1'b0;
            valid2 <= 1'b0;
            valid3 <= 1'b0;
            x0 <= 16'sd0;
            x1 <= 16'sd0;
            x2 <= 16'sd0;
            bypass0 <= 2'd0;
            bypass1 <= 2'd0;
            bypass2 <= 2'd0;
            tag0 <= 32'd0;
            tag1 <= 32'd0;
            tag2 <= 32'd0;
            last0 <= 1'b0;
            last1 <= 1'b0;
            last2 <= 1'b0;
            table0_0 <= 25'sd0;
            table0_1 <= 25'sd0;
            fraction0 <= 3'd0;
            product1 <= 30'sd0;
            table0_2 <= 25'sd0;
            y20_2 <= 27'sd0;
            m_data <= 16'sd0;
            m_tag <= 32'd0;
            m_last <= 1'b0;
        end else begin
            if (ready0) begin
                valid0 <= s_valid;
                if (s_valid) begin
                    x0 <= input_x;
                    bypass0 <= input_bypass;
                    tag0 <= s_tag;
                    last0 <= s_last;
                    table0_0 <= $signed(gelu_table[input_index]);
                    table0_1 <= $signed(gelu_table[input_index + 10'd1]);
                    fraction0 <= input_fraction;
                end
            end
            if (ready1) begin
                valid1 <= valid0;
                if (valid0) begin
                    x1 <= x0;
                    bypass1 <= bypass0;
                    tag1 <= tag0;
                    last1 <= last0;
                    product1 <= delta0 * $signed({1'b0, fraction0});
                    table0_2 <= table0_0;
                end
            end
            if (ready2) begin
                valid2 <= valid1;
                if (valid1) begin
                    x2 <= x1;
                    bypass2 <= bypass1;
                    tag2 <= tag1;
                    last2 <= last1;
                    y20_2 <= interpolated_y20;
                end
            end
            if (ready3) begin
                valid3 <= valid2;
                if (valid2) begin
                    m_data <= bypass2 == 2'd1 ? x2 :
                              bypass2 == 2'd2 ? 16'sd0 : rne27_12(y20_2);
                    m_tag <= tag2;
                    m_last <= last2;
                end
            end
        end
    end
endmodule
