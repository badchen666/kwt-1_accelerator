`timescale 1ns/1ps
module tb_gelu_q88;
    localparam integer COUNT = 65536;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg s_valid;
    wire s_ready;
    reg signed [15:0] s_data;
    reg [31:0] s_tag;
    reg s_last;
    wire m_valid;
    reg m_ready;
    wire signed [15:0] m_data;
    wire [31:0] m_tag;
    wire m_last;
    wire busy;

    reg [31:0] vectors [0:COUNT-1];
    integer drive_index, receive_index, cycle, watchdog, full_rate_input_cycles;
    reg [31:0] prng;
    reg previous_stall;
    reg signed [15:0] stalled_data;
    reg [31:0] stalled_tag;
    reg stalled_last;

    gelu_q88 dut (
        .clk(clk), .rst_n(rst_n), .s_valid(s_valid), .s_ready(s_ready),
        .s_data(s_data), .s_tag(s_tag), .s_last(s_last),
        .m_valid(m_valid), .m_ready(m_ready), .m_data(m_data),
        .m_tag(m_tag), .m_last(m_last), .busy(busy)
    );

    task run_suite(input integer random_mode);
        begin
            rst_n = 0;
            s_valid = 0;
            s_data = 0;
            s_tag = 0;
            s_last = 0;
            m_ready = 0;
            drive_index = 0;
            receive_index = 0;
            cycle = 0;
            watchdog = 0;
            full_rate_input_cycles = 0;
            previous_stall = 0;
            prng = 32'h9e3779b9;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            while ((receive_index < COUNT || busy) && watchdog < 600000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
                prng = prng * 32'd1664525 + 32'd1013904223;
                m_ready = random_mode ? (prng[2:0] != 0) : 1'b1;
                s_valid = drive_index < COUNT &&
                          (!random_mode || prng[5:3] != 0);
                s_data = vectors[drive_index < COUNT ? drive_index : 0][31:16];
                s_tag = drive_index;
                s_last = drive_index == COUNT-1;

                @(posedge clk);
                cycle = cycle + 1;
                if (previous_stall && (!m_valid || m_data !== stalled_data ||
                    m_tag !== stalled_tag || m_last !== stalled_last))
                    $fatal(1, "GELU output changed while stalled suite=%0d index=%0d",
                           random_mode, receive_index);
                previous_stall = m_valid && !m_ready;
                stalled_data = m_data;
                stalled_tag = m_tag;
                stalled_last = m_last;

                if (s_valid && s_ready) begin
                    drive_index = drive_index + 1;
                    if (!random_mode) full_rate_input_cycles = full_rate_input_cycles + 1;
                end
                if (m_valid && m_ready) begin
                    if (receive_index >= COUNT)
                        $fatal(1, "GELU produced too many outputs");
                    if (m_data !== $signed(vectors[receive_index][15:0]) ||
                        m_tag !== receive_index || m_last !== (receive_index == COUNT-1))
                        $fatal(1, "GELU mismatch suite=%0d index=%0d input=%h got=%h expected=%h tag=%h",
                               random_mode, receive_index, vectors[receive_index][31:16],
                               m_data, vectors[receive_index][15:0], m_tag);
                    receive_index = receive_index + 1;
                end
            end
            if (watchdog >= 600000 || drive_index != COUNT || receive_index != COUNT || busy)
                $fatal(1, "GELU timeout suite=%0d drive=%0d receive=%0d busy=%0d",
                       random_mode, drive_index, receive_index, busy);
            if (!random_mode && full_rate_input_cycles != COUNT)
                $fatal(1, "GELU full-rate input was not II=1");
            $display("GELU_Q88_SUITE_PASS random=%0d codes=%0d cycles=%0d",
                     random_mode, receive_index, cycle);
        end
    endtask

    initial begin
        $readmemh("vxe_design/sim/vectors/gelu_q88/gelu_q88_vectors.mem", vectors);
        run_suite(0);
        run_suite(1);
        $display("GELU_Q88_RTL_PASS codes=%0d suites=2 mismatches=0", COUNT);
        $finish;
    end
endmodule
