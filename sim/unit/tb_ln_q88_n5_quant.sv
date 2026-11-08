`timescale 1ns/1ps
module tb_ln_q88_n5_quant;
    localparam integer SCALE_VECTORS = 32769;
    localparam integer QUANT_VECTORS = 1638424;
    reg [16:0] block_maximum;
    reg signed [15:0] value;
    reg [7:0] scale;
    wire [7:0] selected_scale;
    wire [7:0] code;
    reg [24:0] scale_vectors [0:SCALE_VECTORS-1];
    reg [31:0] quant_vectors [0:QUANT_VECTORS-1];
    reg [7:0] expected;
    integer index;

    ln_q88_signed_scale u_scale (
        .block_maximum(block_maximum), .scale(selected_scale)
    );
    ln_q88_signed_e4m3 u_encoder (
        .value(value), .scale(scale), .code(code)
    );

    initial begin
        $readmemh("vxe_design/sim/vectors/n5/n5_scale_vectors.mem", scale_vectors);
        $readmemh("vxe_design/sim/vectors/n5/n5_e4m3_vectors.mem", quant_vectors);
        value = 0;
        scale = 0;
        for (index = 0; index < SCALE_VECTORS; index = index + 1) begin
            block_maximum = scale_vectors[index][24:8];
            expected = scale_vectors[index][7:0];
            #1;
            if (selected_scale !== expected)
                $fatal(1, "scale mismatch maximum=%0d got=%0d expected=%0d",
                       block_maximum, selected_scale, expected);
        end
        block_maximum = 0;
        for (index = 0; index < QUANT_VECTORS; index = index + 1) begin
            value = quant_vectors[index][31:16];
            scale = quant_vectors[index][15:8];
            expected = quant_vectors[index][7:0];
            #1;
            if (code !== expected)
                $fatal(1, "signed E4M3 mismatch index=%0d value=%0d scale=%0d got=%h expected=%h",
                       index, value, scale, code, expected);
        end
        $display("LN_Q88_N5_QUANT_PASS scale=%0d signed_codes=%0d", SCALE_VECTORS, QUANT_VECTORS);
        $finish;
    end
endmodule
