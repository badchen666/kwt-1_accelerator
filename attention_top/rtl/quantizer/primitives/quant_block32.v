// One 32-element MXFP8 quantizer block:
//   zero-masked FP32[31:0] -> absmax -> E8M0 scale -> 32 x E4M3 (RNE)
// All-zero (or all-NaN) blocks are forced to 0x00 and scale 0, as required by
// spec v1.1 section 7.2.  The block is combinational so the top can reuse one
// instance for ACT blocks and for each WGT lane.
module quant_block32 (
    input  wire [32*32-1:0] elems,
    output wire [255:0]     codes,
    output wire [7:0]       scale,
    output wire [31:0]      absmax
);

    wire [7:0] enc_code [0:31];
    wire       zero_block;
    assign zero_block = (absmax == 32'h0000_0000);

    quant_absmax32 u_absmax (
        .elems  (elems),
        .absmax (absmax)
    );

    quant_scale_e8m0 u_scale (
        .absmax (absmax),
        .scale  (scale)
    );

    genvar gi;
    generate
        for (gi = 0; gi < 32; gi = gi + 1) begin : g_enc
            quant_fp32_to_e4m3 u_enc (
                .x     (elems[gi*32 +: 32]),
                .scale (scale),
                .code  (enc_code[gi])
            );
            assign codes[gi*8 +: 8] = zero_block ? 8'h00 : enc_code[gi];
        end
    endgenerate

endmodule
