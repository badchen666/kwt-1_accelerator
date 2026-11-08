`timescale 1ns/1ps
module tb_ln_q88_rsqrt_lut;
    localparam integer CASES = 69940;
    reg clk = 0;
    reg rst_n = 0;
    reg start = 0;
    reg [43:0] variance = 0;
    reg constant_row = 0;
    wire done;
    wire [17:0] reciprocal;
    wire range_error;
    reg [63:0] vectors [0:CASES-1];
    integer due [0:CASES-1];
    integer index, received, cycle, watchdog;

    ln_q88_rsqrt_lut dut (
        .clk(clk), .rst_n(rst_n), .start(start), .variance(variance),
        .constant_row(constant_row), .done(done), .reciprocal(reciprocal),
        .range_error(range_error)
    );
    always #5 clk = ~clk;
    integer debug_write;
    reg signed [31:0] debug_product [0:CASES-1];
    reg signed [31:0] debug_interp [0:CASES-1];
    reg [63:0] debug_final [0:CASES-1];
    reg signed [7:0] debug_shift [0:CASES-1];
    always @(posedge clk) begin
        cycle = cycle + 1;
        if (dut.valid_s1) begin
            debug_product[debug_write] = dut.interpolation_product;
            debug_interp[debug_write] = dut.interpolated;
            debug_final[debug_write] = dut.final_rounded;
            debug_shift[debug_write] = dut.shift_s1;
            debug_write = debug_write + 1;
        end
    end

    task check_output;
        begin
            if (done) begin
                if (received >= CASES)
                    $fatal(1, "Unexpected extra output at cycle %0d", cycle);
                if (reciprocal !== vectors[received][19:2] ||
                    range_error !== vectors[received][0]) begin
                    $display("DEBUG product=%0d interp=%0d shift=%0d final=%0d",
                             debug_product[received], debug_interp[received],
                             debug_shift[received], debug_final[received]);
                    $fatal(1, "LUT mismatch case=%0d V=%0d R=%0d expected=%0d error=%0d expected_error=%0d",
                           received, vectors[received][63:20], reciprocal,
                           vectors[received][19:2], range_error, vectors[received][0]);
                end
                if (cycle != due[received])
                    $fatal(1, "Latency mismatch case=%0d got=%0d expected=%0d",
                           received, cycle, due[received]);
                received = received + 1;
            end
        end
    endtask

    initial begin
        $readmemh("vxe_design/sim/vectors/rsqrt_lut_a6/rsqrt_lut_cases.mem", vectors);
        cycle = 0;
        received = 0;
        debug_write = 0;
        repeat (4) @(negedge clk);
        rst_n = 1;
        for (index = 0; index < CASES; index = index + 1) begin
            @(negedge clk);
            check_output();
            variance = vectors[index][63:20];
            constant_row = vectors[index][1];
            start = 1;
            due[index] = cycle + 3;
        end
        @(negedge clk);
        check_output();
        start = 0;
        variance = 0;
        constant_row = 0;
        watchdog = 0;
        while (received < CASES && watchdog < 16) begin
            @(negedge clk);
            check_output();
            watchdog = watchdog + 1;
        end
        if (received != CASES)
            $fatal(1, "Missing outputs received=%0d expected=%0d", received, CASES);
        @(negedge clk);
        check_output();
        if (done)
            $fatal(1, "Done did not deassert");
        $display("LN_Q88_RSQRT_LUT_ALL_PASS cases=%0d latency=3 II=1 table_bits=2340", CASES);
        $finish;
    end
endmodule
