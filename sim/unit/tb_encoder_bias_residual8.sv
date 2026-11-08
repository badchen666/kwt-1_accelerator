`timescale 1ns/1ps
module tb_encoder_bias_residual8;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0, s_valid = 0, s_last = 0, m_ready = 1;
    reg [255:0] s_y = 0, s_bias = 0, s_residual = 0;
    reg [7:0] s_lane_valid = 0;
    reg [31:0] s_tag = 0;
    wire s_ready, m_valid, m_last;
    wire [255:0] m_bias_sum, m_fp32;
    wire [127:0] m_fx16;
    wire [15:0] m_error;
    wire [7:0] m_lane_valid;
    wire [31:0] m_tag;
    encoder_bias_residual8 dut (.*);

    reg [255:0] y [0:2047], bias [0:2047], residual [0:2047];
    reg [255:0] expected_bias [0:2047], expected_fp32 [0:2047];
    reg [127:0] expected_fx16 [0:2047];
    reg [15:0] expected_error [0:2047];
    reg [7:0] expected_lanes [0:2047];
    reg [31:0] expected_tag [0:2047];
    reg expected_last [0:2047];
    integer total, sent = 0, received = 0, cycles = 0, stalls = 0;
    integer previous_send = -1, min_interval = 1000000, first_latency = -1, send_cycle = 0;
    integer ready_mode = 0, lane;
    reg [31:0] random_state = 32'h81e12026;
    reg held = 0;
    reg [696:0] held_output;
    string directory;

    always @(negedge clk) begin
        random_state = {random_state[30:0], random_state[31]^random_state[21]^random_state[1]^random_state[0]};
        m_ready = ready_mode == 0 || (ready_mode == 1 && (random_state[0] || random_state[5]));
    end

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (!rst_n) held <= 0;
        else begin
            if (held && (!m_valid || {m_last,m_tag,m_lane_valid,m_error,m_fx16,m_fp32,m_bias_sum} !== held_output))
                $fatal(1, "output changed under backpressure");
            held <= m_valid && !m_ready;
            held_output <= {m_last,m_tag,m_lane_valid,m_error,m_fx16,m_fp32,m_bias_sum};
            if (s_valid && s_ready) begin
                if (previous_send >= 0 && cycles - previous_send < min_interval)
                    min_interval = cycles - previous_send;
                if (sent == 0) send_cycle = cycles;
                previous_send = cycles;
                sent = sent + 1;
            end
            if (m_valid && m_ready) begin
                if (received >= sent) $fatal(1, "unsolicited output");
                if (m_bias_sum !== expected_bias[received] || m_fp32 !== expected_fp32[received] ||
                    m_fx16 !== expected_fx16[received] || m_error !== expected_error[received] ||
                    m_lane_valid !== expected_lanes[received] || m_tag !== expected_tag[received] ||
                    m_last !== expected_last[received]) begin
                    for (lane = 0; lane < 8; lane = lane + 1)
                        if (expected_lanes[received][lane] &&
                            (m_fp32[lane*32 +: 32] !== expected_fp32[received][lane*32 +: 32] ||
                             m_fx16[lane*16 +: 16] !== expected_fx16[received][lane*16 +: 16] ||
                             m_error[lane*2 +: 2] !== expected_error[received][lane*2 +: 2]))
                            $display("lane=%0d got fp32=%h fx16=%h err=%0d expected fp32=%h fx16=%h err=%0d",
                                lane, m_fp32[lane*32 +: 32], m_fx16[lane*16 +: 16], m_error[lane*2 +: 2],
                                expected_fp32[received][lane*32 +: 32], expected_fx16[received][lane*16 +: 16],
                                expected_error[received][lane*2 +: 2]);
                    $fatal(1, "mismatch beat=%0d tag=%h expected=%h", received, m_tag, expected_tag[received]);
                end
                if (received == 0) first_latency = cycles - send_cycle;
                received = received + 1;
            end
            if (m_valid && !m_ready) stalls = stalls + 1;
        end
    end

    task drive_beat(input integer index);
        begin
            @(negedge clk);
            s_y = y[index]; s_bias = bias[index]; s_residual = residual[index];
            s_lane_valid = expected_lanes[index]; s_tag = expected_tag[index]; s_last = expected_last[index];
            s_valid = 1;
            @(posedge clk);
            while (!s_ready) @(posedge clk);
            if (ready_mode == 1 && random_state[9:8] == 0) begin
                @(negedge clk); s_valid = 0;
                repeat (2) @(negedge clk);
            end
        end
    endtask

    integer index;
    initial begin
        if (!$value$plusargs("directory=%s", directory) || !$value$plusargs("count=%d", total))
            $fatal(1, "missing directory/count");
        $readmemh({directory,"/y.hex"}, y, 0, total-1);
        $readmemh({directory,"/bias.hex"}, bias, 0, total-1);
        $readmemh({directory,"/residual.hex"}, residual, 0, total-1);
        $readmemh({directory,"/bias_sum.hex"}, expected_bias, 0, total-1);
        $readmemh({directory,"/fp32.hex"}, expected_fp32, 0, total-1);
        $readmemh({directory,"/fx16.hex"}, expected_fx16, 0, total-1);
        $readmemh({directory,"/error.hex"}, expected_error, 0, total-1);
        $readmemh({directory,"/lane_valid.hex"}, expected_lanes, 0, total-1);
        $readmemh({directory,"/tag.hex"}, expected_tag, 0, total-1);
        $readmemh({directory,"/last.hex"}, expected_last, 0, total-1);
        repeat (4) @(negedge clk); rst_n = 1;
        // Initial continuous segment proves II=1 before random stalls begin.
        ready_mode = 0;
        for (index = 0; index < 32; index = index + 1) drive_beat(index);
        ready_mode = 1;
        for (index = 32; index < total; index = index + 1) drive_beat(index);
        @(negedge clk); s_valid = 0;
        wait (received == total);
        if (min_interval != 1) $fatal(1, "II is not one: %0d", min_interval);
        // Reset must cancel an in-flight frame and leave no stale output.
        drive_beat(0);
        repeat (3) @(negedge clk);
        rst_n = 0; s_valid = 0;
        repeat (3) @(negedge clk); rst_n = 1; ready_mode = 0;
        repeat (12) begin
            @(negedge clk);
            if (m_valid || !s_ready) $fatal(1, "reset residue");
        end
        $display("E1_VECTOR_PASS beats=%0d elements<= %0d stalls=%0d first_latency=%0d min_interval=%0d reset_cancel=1",
                 total, total*8, stalls, first_latency, min_interval);
        $finish;
    end
    initial begin #100000000; $fatal(1, "watchdog"); end
endmodule
