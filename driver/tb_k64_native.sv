`timescale 1ns/1fs
module tb_k64_native;
    import "DPI-C" function void cold_begin(input int cycle);
    import "DPI-C" function void epower_task(input int sequence_id, input int cycle);
    import "DPI-C" function void epower_completed(input int layers);
    import "DPI-C" function void epower_end();
    localparam ACT = 1584, PAR = 6584, IMAGE = ACT + 12*PAR, OUT = 1584;
    reg hfextclk = 0, lfextclk = 0, erst_n = 0, fast_boot = 1;
    initial forever begin #3.333333 hfextclk = 1; #3.333334 hfextclk = 0; end
    initial forever #(fast_boot ? 50.0 : 15258.7890625) lfextclk = ~lfextclk;

    reg load_valid = 0, load_read = 0;
    wire load_ready, load_rsp_valid, load_rsp_error;
    reg [17:0] load_addr = 0;
    reg [31:0] load_data = 0;
    wire [31:0] load_rsp_data;
    reg source_valid = 0;
    wire source_ready, source_rsp_valid, source_rsp_error;
    reg [31:0] source_addr = 0, source_data = 0;

    e203_soc_top dut (
        .sysbus_load_valid(source_valid), .sysbus_load_ready(source_ready), .sysbus_load_read(1'b0),
        .sysbus_load_addr(source_addr), .sysbus_load_wdata(source_data), .sysbus_load_wmask(4'hf),
        .sysbus_load_rsp_valid(source_rsp_valid), .sysbus_load_rsp_ready(1'b1),
        .sysbus_load_rsp_error(source_rsp_error), .sysbus_load_rsp_data(),
        .hfextclk(hfextclk), .lfextclk(lfextclk),
        .platform_load_valid(load_valid), .platform_load_ready(load_ready), .platform_load_addr(load_addr),
        .platform_load_read(load_read), .platform_load_wdata(load_data), .platform_load_wmask(4'hf),
        .platform_load_rsp_valid(load_rsp_valid), .platform_load_rsp_ready(1'b1),
        .platform_load_rsp_error(load_rsp_error), .platform_load_rsp_data(load_rsp_data),
        .io_pads_aon_erst_n_i_ival(erst_n), .io_pads_bootrom_n_i_ival(1'b0),
        .io_pads_jtag_TCK_i_ival(1'b0), .io_pads_jtag_TMS_i_ival(1'b1), .io_pads_jtag_TDI_i_ival(1'b1),
        .io_pads_gpioA_i_ival(32'hffffffff), .io_pads_gpioB_i_ival(32'hffffffff),
        .io_pads_qspi0_dq_0_i_ival(1'b1), .io_pads_qspi0_dq_1_i_ival(1'b1),
        .io_pads_qspi0_dq_2_i_ival(1'b1), .io_pads_qspi0_dq_3_i_ival(1'b1),
        .io_pads_dbgmode0_n_i_ival(1'b1), .io_pads_dbgmode1_n_i_ival(1'b1),
        .io_pads_dbgmode2_n_i_ival(1'b1), .io_pads_aon_pmu_dwakeup_n_i_ival(1'b1)
    );

    `define KE dut.u_k64_bridge.engine
    `define KSE `KE.u_kse
    `define ARRAY `KSE.u_mm.u_arr
    integer cycle = 0, first_cycle = -1, final_cycle = -1;
    integer sys_commands = 0, sys_responses = 0, host_words = 0, cpu_reads = 0, cpu_writes = 0;
    integer dma_in = 0, dma_param = 0, dma_out = 0, dma_acks = 0;
    integer sent_output = 0, replied_output = 0, releases = 0, last_cpu_load = -1;
    integer task_id = 0, phases_layer = -1, phases_state = -1, phases_start = 0;
    integer phases_issue = 0, phases_weight = 0, phases_bank_wr = 0, phases_act_read = 0;
    integer observed_submit = 0, observed_complete = 0;
    integer control_count = 0, seed = 11;
    integer sram_read_edges = 0, sram_write_edges = 0, sram_issue_edges = 0;
    integer pair_reuses = 0;
    integer sram_write_blocks = 0, sram_reads_before_a = 0;
    reg [31:0] random_state = 1;
    reg [31:0] image [0:IMAGE-1], expected [0:OUT-1];
    reg out_reqs [0:15];
    integer qhead = 0, qtail = 0, qused = 0;
    wire shared_fire = dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready;
    wire dma_fire = dut.sb_ext_cmd_valid[0] && dut.sb_ext_cmd_ready[0];
    wire dma_rsp = dut.sb_ext_rsp_valid[0] && dut.sb_ext_rsp_ready[0];

    localparam int release_bytes [0:19-1] = '{6336, 7424, 8480, 9536, 10592, 11648, 12704, 32672, 59008, 85344, 111680, 138016, 164352, 190688, 217024, 243360, 269696, 296032, 322368};
    localparam int staging_prefix_end [0:6] = '{272, 536, 800, 1064, 1328, 1592, 6584};
    integer host_jitter = 0;
    integer confirmed_image_words = 0, published_bytes = 0;
    integer first_q_cycle = -1, first_ld_cb_cycle = -1;
    bit shared_image_write [0:15];
    integer shared_head = 0, shared_tail = 0, shared_used = 0;

    task automatic audit_release;
        if (first_q_cycle < 0 && `ARRAY.feed_valid)
            first_q_cycle = cycle-first_cycle;
        if (first_ld_cb_cycle < 0 && `KSE.ld_cb != 0)
            first_ld_cb_cycle = cycle-first_cycle;
        if (dma_fire && dut.sb_ext_cmd_read[0]) begin
            if (dut.sb_ext_cmd_addr[1:0] != 0 || dut.sb_ext_cmd_addr[31:0] < 32'ha0000000 ||
                dut.sb_ext_cmd_addr[31:0] - 32'ha0000000 + 32'd4 > 32'(published_bytes))
                $fatal(1, "K64 DMA at %08h exceeded the published %0d bytes",
                       dut.sb_ext_cmd_addr[31:0], published_bytes);
        end
        if (shared_fire) begin
            bit payload;
            payload = !dut.sysmem_icb_cmd_read && dut.sysmem_icb_cmd_addr >= 32'ha0000000 &&
                      dut.sysmem_icb_cmd_addr < 32'ha0000000 + 4*IMAGE;
            if (payload &&
                (dut.sysmem_icb_cmd_addr !== 32'ha0000000 + 4*cpu_writes ||
                 dut.sysmem_icb_cmd_wmask !== 4'hf ||
                 dut.sysmem_icb_cmd_wdata !== image[cpu_writes]))
                $fatal(1, "K64 CPU copy differs from the image at word %0d", cpu_writes);
            if (!dut.sysmem_icb_cmd_read && dut.sysmem_icb_cmd_addr == 32'ha007f004) begin
                if (releases >= 19 ||
                    dut.sysmem_icb_cmd_wdata !== 32'(release_bytes[releases]) ||
                    dut.sysmem_icb_cmd_wmask !== 4'hf ||
                    dut.sysmem_icb_cmd_wdata > 32'(4*confirmed_image_words))
                    $fatal(1, "K64 release %0d publishes %0d bytes with %0d words confirmed",
                           releases, dut.sysmem_icb_cmd_wdata, confirmed_image_words);
                published_bytes = int'(dut.sysmem_icb_cmd_wdata);
                $display("K64_WATERMARK index=%0d bytes=%0d cycle=%0d", releases, published_bytes, cycle-first_cycle);
            end
            if (shared_used == 16)
                $fatal(1, "K64 shared response queue overflow");
            shared_image_write[shared_tail] = payload;
            shared_tail = (shared_tail+1)%16;
            shared_used++;
        end
        if (dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready) begin
            if (shared_used == 0)
                $fatal(1, "K64 shared response without a command");
            if (shared_image_write[shared_head] && !dut.sysmem_icb_rsp_err)
                confirmed_image_words++;
            shared_head = (shared_head+1)%16;
            shared_used--;
        end
    endtask

    wire clock_audit_active = first_cycle >= 0 && final_cycle < 0;
    for (genvar lane = 0; lane < 8; lane++) begin : g_dot_clock
        for (genvar stage = 0; stage < 6; stage++) begin : g_stage
            k64_check_clock #(.PATH($sformatf(
                "u_k64_bridge/engine/u_kse/u_mm/u_arr/g_bank[%0d].llmt/g_stage[%0d].u_gate/u_cell", lane, stage)))
            u_check(.clk(dut.kwt_clk), .active(clock_audit_active),
                    .enable(`ARRAY.g_bank[lane].llmt.stage_enable[stage]),
                    .gclk(`ARRAY.g_bank[lane].llmt.stage_clk[stage]));
        end
    end
    for (genvar g = 0; g < 3; g++) begin : g_capture_clock
        for (genvar branch = 0; branch < 2; branch++) begin : g_branch
            k64_check_clock #(.PATH($sformatf(
                "u_k64_bridge/engine/u_kse/u_mm/u_arr/u_weights/g_return[%0d].g_branch[%0d].u_gate/u_cell", g, branch)))
            u_check(.clk(dut.kwt_clk), .active(clock_audit_active), .enable(`ARRAY.u_weights.capture_enable[g]),
                    .gclk(`ARRAY.u_weights.capture_clk[2*g+branch]));
        end
    end
    k64_check_clock #(.PATH("u_k64_bridge/engine/u_kse/g_sm_icg.u_gate/u_cell"))
        u_check_sm(.clk(dut.kwt_clk), .active(clock_audit_active),
                   .enable(`KE.u_kse.sm_icg_en), .gclk(`KE.u_kse.sm_gclk));
    k64_check_clock #(.PATH("u_k64_bridge/engine/u_kse/g_ln_icg.u_gate/u_cell"))
        u_check_ln(.clk(dut.kwt_clk), .active(clock_audit_active),
                   .enable(`KE.u_kse.ln_icg_en), .gclk(`KE.u_kse.ln_gclk));
    k64_check_clock #(.PATH("u_k64_bridge/engine/u_kse/u_ldr/g_ldr_icg.u_gate/u_cell"))
        u_check_ldr(.clk(dut.kwt_clk), .active(clock_audit_active),
                    .enable(`KE.u_kse.u_ldr.ldr_icg_en), .gclk(`KE.u_kse.u_ldr.ldr_gclk));

    function automatic bit staging(input [31:0] address);
        return (address >= 32'ha0050000 && address < 32'ha0058000) ||
               (address >= 32'ha0070000 && address < 32'ha0078000);
    endfunction

    task automatic dtcm_access(input bit read, input [17:0] address,
                               input [31:0] data, output [31:0] response);
        int n;
        random_state = random_state * 1664525 + 1013904223;
        control_count++;
        if (control_count % 64 == 0) repeat (random_state[3:0]) @(negedge dut.kwt_clk);
        @(negedge dut.kwt_clk);
        load_valid = 1; load_read = read; load_addr = address; load_data = data; n = 0;
        @(posedge dut.kwt_clk);
        while (!load_ready) begin
            n++; if (n > 2000) $fatal(1, "DTCM request stalled");
            @(posedge dut.kwt_clk);
        end
        @(negedge dut.kwt_clk);
        load_valid = 0; n = 0;
        while (!load_rsp_valid) begin
            n++; if (n > 2000) $fatal(1, "DTCM response stalled");
            @(negedge dut.kwt_clk);
        end
        if (load_rsp_error) $fatal(1, "DTCM control response error");
        response = load_rsp_data;
        @(negedge dut.kwt_clk);
    endtask

    task automatic source_store(input [31:0] address, input [31:0] data);
        int n;
        @(negedge dut.kwt_clk);
        source_addr = address; source_data = data; source_valid = 1; n = 0;
        @(posedge dut.kwt_clk);
        while (!source_ready) begin
            n++; if (n > 10000) $fatal(1, "SystemBus host command timeout");
            @(posedge dut.kwt_clk);
        end
        @(negedge dut.kwt_clk);
        source_valid = 0; n = 0;
        while (!source_rsp_valid) begin
            n++; if (n > 10000) $fatal(1, "SystemBus host response timeout");
            @(negedge dut.kwt_clk);
        end
        if (source_rsp_error) $fatal(1, "SystemBus host response error");
        @(negedge dut.kwt_clk);
    endtask

    task automatic close_phase;
        if (phases_state >= 0)
            $display("K64_PHASE task=%0d layer=%0d phase=%0d start=%0d end=%0d issue=%0d weight_issue=%0d bank_write_cycles=%0d activation_reads=%0d",
                     task_id, phases_layer, phases_state, phases_start, cycle-first_cycle,
                     phases_issue, phases_weight, phases_bank_wr, phases_act_read);
    endtask

    always @(posedge dut.kwt_clk) begin
        cycle++;
        if (dut.kwt_rst_n && first_cycle >= 0 && final_cycle < 0) begin
            if (source_valid && source_ready) begin
                if (!staging(source_addr)) $fatal(1, "Host data bypassed the staging banks");
                host_words++;
            end
            audit_release();
            if (shared_fire) begin
                sys_commands++;
                if (dut.sysmem_icb_cmd_read && staging(dut.sysmem_icb_cmd_addr)) cpu_reads++;
                if (!dut.sysmem_icb_cmd_read && dut.sysmem_icb_cmd_addr >= 32'ha0000000 &&
                    dut.sysmem_icb_cmd_addr < 32'ha0000000 + 4*IMAGE) begin
                    cpu_writes++;
                    last_cpu_load = cycle;
                end
                if (!dut.sysmem_icb_cmd_read && dut.sysmem_icb_cmd_addr == 32'ha007f004) releases++;
            end
            if (dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready) begin
                if (dut.sysmem_icb_rsp_err) $fatal(1, "Shared SRAM response error");
                sys_responses++;
            end
            if (dma_fire) begin
                if (qused >= 16) $fatal(1, "DMA audit queue overflow");
                out_reqs[qtail] = !dut.sb_ext_cmd_read[0];
                qtail = (qtail+1)%16; qused++;
                if (!dut.sb_ext_cmd_read[0]) begin
                    if (sent_output >= OUT || dut.sb_ext_cmd_addr[31:0] !== 32'ha0060000 + 4*sent_output ||
                        dut.sb_ext_cmd_wmask[3:0] !== 4'hf || dut.sb_ext_cmd_wdata[31:0] !== expected[sent_output])
                        $fatal(1, "Output %0d got %08h expected %08h at %08h", sent_output,
                               dut.sb_ext_cmd_wdata[31:0], expected[sent_output], dut.sb_ext_cmd_addr[31:0]);
                    sent_output++;
                    dma_out++;
                end else if (dut.sb_ext_cmd_addr[31:0] < 32'ha0000000 + 4*ACT) dma_in++;
                else if (dut.sb_ext_cmd_addr[31:0] < 32'ha0000000 + 4*IMAGE) dma_param++;
                else $fatal(1, "DMA read outside the released image");
            end
            if (dma_rsp) begin
                if (qused <= 0 || dut.sb_ext_rsp_err[0]) $fatal(1, "DMA response accounting");
                dma_acks++;
                if (out_reqs[qhead]) replied_output++;
                qhead = (qhead+1)%16; qused--;
                if (replied_output == OUT) begin
                    final_cycle = cycle;
                    epower_task(0, cycle);
                end
            end
            if (`KE.k_cmd_hs) observed_submit++;
            if (`KSE.done) observed_complete++;
            if (phases_layer != int'(`KSE.layer) || phases_state != int'(`KSE.phase)) begin
                close_phase();
                phases_layer = int'(`KSE.layer); phases_state = int'(`KSE.phase);
                phases_start = cycle-first_cycle;
                phases_issue = 0; phases_weight = 0; phases_bank_wr = 0; phases_act_read = 0;
            end
            if (`ARRAY.sram_read) begin
                sram_read_edges++;
                if (!`ARRAY.issuing) sram_reads_before_a++;
            end
            if (`ARRAY.sram_write) sram_write_edges++;
            if (`ARRAY.issuing && `ARRAY.ld_busy) sram_write_blocks++;
            if (`ARRAY.feed_fire) begin
                sram_issue_edges++;
                if (!`ARRAY.release_weight) pair_reuses++;
                phases_issue++;
                if (`ARRAY.row_w4) phases_weight++;
            end
            if (|`ARRAY.ld_row_we || |`ARRAY.ld_col_we) phases_bank_wr++;
            if (`KSE.u_mm.rd_en) phases_act_read++;
        end
    end

    initial begin
        string data;
        int offset, length, prefix;
        reg [31:0] status;
        if (!$value$plusargs("DATA=%s", data)) $fatal(1, "Environment requires DATA");
        void'($value$plusargs("TASK=%d", task_id));
        void'($value$plusargs("SEED=%d", seed));
        random_state = 32'(seed);
        void'($value$plusargs("HOST_JITTER=%d", host_jitter));
        if (host_jitter < 0 || host_jitter > 1024) $fatal(1, "Invalid HOST_JITTER");
        $readmemh($sformatf("%s/task_%02d_img.hex", data, task_id), image);
        $readmemh($sformatf("%s/task_%02d_out.hex", data, task_id), expected);
        repeat (40) @(negedge lfextclk);
        erst_n = 1;
        wait(dut.kwt_rst_n);
        repeat (32) @(negedge dut.kwt_clk);
        erst_n = 0;
        wait(!dut.kwt_rst_n);
        repeat (40) @(negedge lfextclk);
        erst_n = 1;
        wait(dut.kwt_rst_n);
        repeat (16) @(negedge dut.kwt_clk);
        status = 0;
        while (status != 32'h52545931) dtcm_access(1, 18'h3fffc, 0, status);
        fast_boot = 0;
        repeat (4) @(posedge lfextclk);
        @(posedge dut.kwt_clk);
        first_cycle = cycle;
        cold_begin(cycle);
        $display("K64_BOOT_READY first_cycle=%0d", first_cycle);
        $fflush();
        offset = 0;
        for (int seg = 0; seg <= 12; seg++) begin
            if (seg >= 2) begin
                status = 0;
                while (status < 32'(seg-1)) dtcm_access(1, 18'h3fff4, 0, status);
            end
            length = seg == 0 ? ACT : PAR;
            prefix = 0;
            for (int i = 0; i < length; i++) begin
                bit publish_prefix;
                publish_prefix = seg == 1 && i+1 == staging_prefix_end[prefix];
                if (host_jitter != 0 && (i % 64 == 63 || i == length-1 || publish_prefix)) begin
                    random_state = random_state * 1664525 + 1013904223;
                    repeat (random_state % (host_jitter+1)) @(negedge dut.kwt_clk);
                end
                source_store((seg[0] ? 32'ha0070000 : 32'ha0050000) + 4*i, image[offset+i]);
                if (publish_prefix) begin
                    // Cumulative ready bits remain visible if the CPU is still copying.
                    dtcm_access(0, 18'h3fff8, (32'd1 << (prefix+1))-32'd1, status);
                    $display("K64_HOST_PREFIX words=%0d cycle=%0d", i+1, cycle-first_cycle);
                    prefix++;
                end
            end
            if (seg != 1)
                dtcm_access(0, seg[0] ? 18'h3fff8 : 18'h3fff0, 32'(seg+1), status);
            $display("K64_HOST_SEGMENT task=%0d segment=%0d cycle=%0d", task_id, seg, cycle-first_cycle);
            $fflush();
            offset += length;
        end
        status = 0;
        while (status == 0 || status == 12) dtcm_access(1, 18'h3fff8, 0, status);
        if (status != 32'h600d000c) $fatal(1, "Firmware failed status=%08h", status);
        if (final_cycle <= first_cycle || observed_submit != 12 || host_words != IMAGE ||
            cpu_reads != IMAGE || cpu_writes != IMAGE || dma_in != ACT || dma_param != 12*PAR ||
            dma_out != OUT || replied_output != OUT || qused != 0 || releases != 19 || `KE.done_cnt != 12 || confirmed_image_words != IMAGE || first_q_cycle < 0 || first_ld_cb_cycle < 0)
            $fatal(1, "Audit failed host=%0d cpu=%0d/%0d dma=%0d/%0d/%0d release=%0d", host_words,
                   cpu_reads, cpu_writes, dma_in, dma_param, dma_out, releases);
        close_phase();
        $display("K64_FIRST_Q cycle=%0d ld_cb_cycle=%0d", first_q_cycle, first_ld_cb_cycle);
        $display("K64_SOC_PASS task=%0d seed=%0d cycles=%0d load_end=%0d commands=%0d responses=%0d host_words=%0d cpu_reads=%0d cpu_writes=%0d dma_reads=%0d dma_writes=%0d output_bytes=%0d",
                 task_id, seed, final_cycle-first_cycle, last_cpu_load-first_cycle, sys_commands, sys_responses,
                 host_words, cpu_reads, cpu_writes, dma_in+dma_param, dma_out, 4*OUT);
        if (sram_issue_edges != 190080 || pair_reuses != 37632 ||
            sram_read_edges != 3*(sram_issue_edges - pair_reuses) || sram_read_edges == 0 || sram_write_edges == 0)
            $fatal(1, "SRAM traffic mismatch");
        $display("K64_SRAM_TRAFFIC read=%0d write=%0d dot_issue=%0d write_during_issue=%0d read_before_a=%0d pair_reuses=%0d",
                 sram_read_edges, sram_write_edges, sram_issue_edges, sram_write_blocks, sram_reads_before_a, pair_reuses);
        epower_completed(12);
        epower_end();
        $finish;
    end
    initial begin
        repeat (8_000_000) @(posedge hfextclk);
        $fatal(1, "K64 timeout cold=%0d host=%0d cpu=%0d param=%0d completed=%0d pc=%08h",
               first_cycle, host_words, cpu_reads, dma_param, `KE.done_cnt,
               dut.u_e203_subsys_top.u_e203_subsys_main.inspect_pc);
    end
endmodule

module k64_check_clock #(parameter string PATH = "") (
    input wire clk, active, enable, gclk
);
    integer expected_edges = 0, gated_edges = 0;
    always @(posedge clk) if (active && enable) expected_edges++;
    always @(posedge gclk) if (active) gated_edges++;
    final begin
        if (expected_edges == 0 || expected_edges != gated_edges)
            $fatal(1, "K64 gate %s saw %0d of %0d enabled edges", PATH, gated_edges, expected_edges);
        $display("K64_ICG_CLOCK path=%s edges=%0d", PATH, gated_edges);
    end
endmodule
