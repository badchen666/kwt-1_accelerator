`timescale 1ns/1ps
module tb_ln_fx16_rsqrt;
    localparam integer CASES = 4105;
    reg clk;
    reg rst_n;
    reg start;
    reg [35:0] variance;
    reg constant_row;
    wire busy, done;
    wire [15:0] reciprocal;
    wire range_error;
    reg [52:0] vectors [0:CASES-1];
    integer index, watchdog, failures, valid_cases, error_cases;

    ln_fx16_rsqrt dut (
        .clk(clk), .rst_n(rst_n), .start(start), .variance(variance),
        .constant_row(constant_row), .busy(busy), .done(done),
        .reciprocal(reciprocal), .range_error(range_error)
    );
    always #5 clk = ~clk;

    initial begin
        $readmemh("vxe_design/vectors/ln_rsqrt_cases.mem", vectors);
        clk = 0;
        rst_n = 0;
        start = 0;
        variance = 0;
        constant_row = 0;
        failures = 0;
        valid_cases = 0;
        error_cases = 0;
        repeat (4) @(negedge clk);
        rst_n = 1;
        for (index = 0; index < CASES; index = index + 1) begin
            @(negedge clk);
            variance = vectors[index][52:17];
            start = 1;
            @(negedge clk);
            start = 0;
            watchdog = 0;
            while (!done && watchdog < 40) begin
                @(negedge clk);
                watchdog = watchdog + 1;
            end
            if (!done) begin
                $display("RSQRT TIMEOUT case=%0d V=%0d", index, variance);
                failures = failures + 1;
            end else begin
                if (reciprocal !== vectors[index][16:1] || range_error !== vectors[index][0]) begin
                    $display("RSQRT FAIL case=%0d V=%0d expected_R=%0d actual_R=%0d expected_err=%0d actual_err=%0d",
                        index, variance, vectors[index][16:1], reciprocal,
                        vectors[index][0], range_error);
                    failures = failures + 1;
                end
                if (vectors[index][0]) error_cases = error_cases + 1;
                else valid_cases = valid_cases + 1;
            end
            if (failures >= 20) $finish(2);
        end
        // Constant rows bypass division and return R=0 without an error.
        @(negedge clk);
        constant_row = 1;
        variance = 1;
        start = 1;
        @(negedge clk);
        start = 0;
        if (!done || reciprocal !== 0 || range_error !== 0) begin
            $display("RSQRT CONSTANT FAIL");
            failures = failures + 1;
        end
        $display("RSQRT_SUMMARY status=%0s cases=%0d valid=%0d range_errors=%0d constant_bypass=1 failures=%0d",
                 failures == 0 ? "PASS" : "FAIL", CASES, valid_cases, error_cases, failures);
        $finish(failures == 0 ? 0 : 1);
    end
endmodule
