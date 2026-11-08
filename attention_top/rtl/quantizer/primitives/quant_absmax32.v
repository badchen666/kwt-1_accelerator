// 32-element float32 absolute-maximum tree.
//
// The magnitude comparison uses the raw positive bit pattern, which is a
// monotonic encoding for finite values and Inf.  NaN is ignored (treated as
// zero); the element encoder also maps NaN to 0x00, so a NaN cannot poison a
// block.  Invalid rows/columns must be zero-masked by the caller before this
// tree, exactly as required by the plan (mask before absmax).
module quant_absmax32 (
    input  wire [32*32-1:0] elems,
    output reg  [31:0]      absmax
);

    integer i;
    reg [31:0] stage0 [0:31];
    reg [31:0] stage1 [0:15];
    reg [31:0] stage2 [0:7];
    reg [31:0] stage3 [0:3];
    reg [31:0] stage4 [0:1];
    reg [31:0] stage5;

    function [31:0] mag_or_zero;
        input [31:0] x;
        begin
            if (x[30:23] == 8'hFF && x[22:0] != 23'd0)
                mag_or_zero = 32'h0000_0000;
            else
                mag_or_zero = {1'b0, x[30:0]};
        end
    endfunction

    // Five balanced comparison levels: 32 -> 16 -> 8 -> 4 -> 2 -> 1.
    // Each level depends only on the previous level, never on a running maximum.
    always @* begin
        for (i = 0; i < 32; i = i + 1)
            stage0[i] = mag_or_zero(elems[i*32 +: 32]);
        for (i = 0; i < 16; i = i + 1)
            stage1[i] = (stage0[2*i] > stage0[2*i+1]) ?
                        stage0[2*i] : stage0[2*i+1];
        for (i = 0; i < 8; i = i + 1)
            stage2[i] = (stage1[2*i] > stage1[2*i+1]) ?
                        stage1[2*i] : stage1[2*i+1];
        for (i = 0; i < 4; i = i + 1)
            stage3[i] = (stage2[2*i] > stage2[2*i+1]) ?
                        stage2[2*i] : stage2[2*i+1];
        for (i = 0; i < 2; i = i + 1)
            stage4[i] = (stage3[2*i] > stage3[2*i+1]) ?
                        stage3[2*i] : stage3[2*i+1];
        stage5 = (stage4[0] > stage4[1]) ? stage4[0] : stage4[1];
        absmax = stage5;
    end

endmodule
