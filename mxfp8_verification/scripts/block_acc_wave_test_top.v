module mxfp8_block_acc_wave_test_top (
    input clk,
    input rst_n,
    input valid_in,
    input last_in,

    input [32*8-1:0] data_in_a,
    input [7:0]      shared_scale_a,
    input [32*8-1:0] data_in_b,
    input [7:0]      shared_scale_b,

    output [31:0]    acc_fp32_out,
    output           valid_out
);

wire [7:0] data_in_a_lane0 = data_in_a[7:0];
wire [7:0] data_in_b_lane0 = data_in_b[7:0];

mxfp8_block_acc u_dut (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in_a(data_in_a),
    .shared_scale_a(shared_scale_a),
    .data_in_b(data_in_b),
    .shared_scale_b(shared_scale_b),
    .acc_fp32_out(acc_fp32_out),
    .valid_out(valid_out)
);

`ifdef MXFP_V3_DUMP_VCD
initial begin
    string vcd_file;
    if ($value$plusargs("MXFP_V3_VCD_FILE=%s", vcd_file)) begin
        $dumpfile(vcd_file);
        $dumpvars(0, clk);
        $dumpvars(0, rst_n);
        $dumpvars(0, valid_in);
        $dumpvars(0, last_in);
        $dumpvars(0, shared_scale_a);
        $dumpvars(0, shared_scale_b);
        $dumpvars(0, data_in_a_lane0);
        $dumpvars(0, data_in_b_lane0);
        $dumpvars(0, valid_out);
        $dumpvars(0, acc_fp32_out);
        // ---- K-stream valid/last/valid_out 逐级对齐 (u_dut internals) ----
        // valid_in -> valid_temp[0..6] 移位 -> valid_temp[5] 喂 stream_acc
        //          -> stream_acc_valid -> d1 -> d2 (= valid_out, exp_b +1)
        $dumpvars(0, u_dut.valid_temp);
        $dumpvars(0, u_dut.last_temp);
        $dumpvars(0, u_dut.nan_temp);
        $dumpvars(0, u_dut.stream_acc_valid);
        $dumpvars(0, u_dut.stream_acc_valid_d1);
        $dumpvars(0, u_dut.stream_acc_valid_d2);
        // ---- stream accumulator value (两 block 累加过程) ----
        $dumpvars(0, u_dut.stream_acc_sum);
        $dumpvars(0, u_dut.stream_acc_carry);
        $dumpvars(0, u_dut.stream_acc_sum_ext);
        $dumpvars(0, u_dut.stream_acc_sum_ext_d1);
        $dumpvars(0, u_dut.leading_zero_count);
        // ---- NaN / overflow sticky (nan_sticky case) ----
        $dumpvars(0, u_dut.stream_nan_sticky);
        $dumpvars(0, u_dut.stream_nan_out);
        $dumpvars(0, u_dut.stream_nan);
        $dumpvars(0, u_dut.stream_shift_overflow_sticky);
        $dumpvars(0, u_dut.stream_shift_overflow_out);
        $dumpvars(0, u_dut.stream_acc_overflow_d1);
        // ---- exp_a 切点寄存链 (展示 +2 延迟来源) ----
        $dumpvars(0, u_dut.acc_sum_exp_reg_d0);
        $dumpvars(0, u_dut.acc_sum_exp_reg_d1);
        $dumpvars(0, u_dut.acc_sum_exp_reg_d2);
        $dumpvars(0, u_dut.acc_sum_exp_reg_d3);
        // ---- phase-3.2 debug: block-stage internals ----
        $dumpvars(0, u_dut.max_exp);
        $dumpvars(0, u_dut.mant_acc_sum_row);
        $dumpvars(0, u_dut.mant_acc_carry_row);
        $dumpvars(0, u_dut.shift_sum);
        $dumpvars(0, u_dut.shift_carry);
        $dumpvars(0, u_dut.shift_overflow);
        $dumpvars(0, u_dut.shift_underflow);
        $dumpvars(0, u_dut.acc_sum_exp);
        $dumpvars(0, u_dut.mant_signed_val_flat_reg);
    end
end
`endif

endmodule
