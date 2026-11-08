// Task command queue, active configuration register file and descriptor-chain control.
module dma_task_cfg_regs (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         cmd_valid,
    output reg          cmd_ready,
    input  wire [31:0]  cmd_desc_addr,
    input  wire [1:0]   cmd_priority,
    input  wire         cmd_abort,
    output reg          busy,
    output reg          done_valid,
    output reg  [15:0]  done_desc_id,
    output reg          done_chain,
    output reg          error_valid,
    output reg  [7:0]   error_code,
    output reg  [15:0]  error_desc_id,
    output reg  [31:0]  error_addr,
    output reg  [15:0]  completed_desc_id,

    output wire         parser_start_valid,
    input  wire         parser_start_ready,
    output wire [31:0]  parser_start_addr,
    output wire [5:0]   parser_chain_count,
    input  wire         parser_busy,
    input  wire         parser_result_valid,
    input  wire [31:0]  parser_w0,
    input  wire [31:0]  parser_w1,
    input  wire [31:0]  parser_w2,
    input  wire [31:0]  parser_w3,
    input  wire [31:0]  parser_w4,
    input  wire [31:0]  parser_w5,
    input  wire [31:0]  parser_w6,
    input  wire [31:0]  parser_w7,
    input  wire         parser_error_valid,
    input  wire [7:0]   parser_error_code,
    input  wire [15:0]  parser_error_desc_id,
    input  wire [31:0]  parser_error_addr,

    output wire         pipe_start_valid,
    input  wire         pipe_start_ready,
    input  wire         pipe_busy,
    input  wire         pipe_done_valid,
    input  wire         pipe_error_valid,
    input  wire [7:0]   pipe_error_code,
    input  wire [31:0]  pipe_error_addr,

    output reg  [31:0]  cfg_w0,
    output reg  [31:0]  cfg_w1,
    output reg  [31:0]  cfg_w2,
    output reg  [31:0]  cfg_w3,
    output reg  [31:0]  cfg_w4,
    output reg  [31:0]  cfg_w5,
    output reg  [31:0]  cfg_w6,
    output reg  [31:0]  cfg_w7,
    output wire         abort
);
    localparam S_IDLE       = 3'd0;
    localparam S_PARSE_REQ  = 3'd1;
    localparam S_PARSE_WAIT = 3'd2;
    localparam S_PIPE_REQ   = 3'd3;
    localparam S_PIPE_WAIT  = 3'd4;
    localparam S_DONE       = 3'd5;
    localparam S_NEXT       = 3'd6;
    localparam S_DRAIN      = 3'd7;
    localparam ERR_ABORTED  = 8'h08;

    reg [2:0] state;
    reg [31:0] current_desc_addr;
    reg [5:0] chain_count;
    reg q_valid [0:1];
    reg [31:0] q_addr [0:1];
    reg [1:0] q_priority [0:1];
    reg start_chain, start_sel, push_slot;
    integer i;

    assign parser_start_valid = state == S_PARSE_REQ;
    assign parser_start_addr = current_desc_addr;
    assign parser_chain_count = chain_count;
    assign pipe_start_valid = state == S_PIPE_REQ;
    assign abort = cmd_valid && cmd_ready && cmd_abort;

    always @* begin
        start_chain = state == S_IDLE && !busy && (q_valid[0] || q_valid[1]);
        start_sel = 1'b0;
        if (!q_valid[0] && q_valid[1])
            start_sel = 1'b1;
        else if (q_valid[0] && q_valid[1] && q_priority[1] > q_priority[0])
            start_sel = 1'b1;
        push_slot = 1'b0;
        if (q_valid[0] && !(start_chain && start_sel == 1'b0))
            push_slot = 1'b1;
        cmd_ready = cmd_abort ? 1'b1 : (!(q_valid[0] && q_valid[1]) || start_chain);
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            current_desc_addr <= 32'd0;
            chain_count <= 6'd0;
            busy <= 1'b0;
            done_valid <= 1'b0;
            done_desc_id <= 16'd0;
            done_chain <= 1'b0;
            error_valid <= 1'b0;
            error_code <= 8'd0;
            error_desc_id <= 16'd0;
            error_addr <= 32'd0;
            completed_desc_id <= 16'd0;
            cfg_w0 <= 0; cfg_w1 <= 0; cfg_w2 <= 0; cfg_w3 <= 0;
            cfg_w4 <= 0; cfg_w5 <= 0; cfg_w6 <= 0; cfg_w7 <= 0;
            for (i = 0; i < 2; i = i + 1) begin
                q_valid[i] <= 1'b0;
                q_addr[i] <= 32'd0;
                q_priority[i] <= 2'd0;
            end
        end else begin
            done_valid <= 1'b0;
            error_valid <= 1'b0;

            if (start_chain) begin
                q_valid[start_sel] <= 1'b0;
                current_desc_addr <= q_addr[start_sel];
                chain_count <= 6'd0;
                busy <= 1'b1;
                error_valid <= 1'b0;
                error_code <= 8'd0;
                state <= S_PARSE_REQ;
            end
            if (cmd_valid && cmd_ready && !cmd_abort) begin
                q_valid[push_slot] <= 1'b1;
                q_addr[push_slot] <= cmd_desc_addr;
                q_priority[push_slot] <= cmd_priority;
            end

            case (state)
                S_IDLE: begin end
                S_PARSE_REQ: begin
                    if (parser_start_ready)
                        state <= S_PARSE_WAIT;
                end
                S_PARSE_WAIT: begin
                    if (parser_result_valid) begin
                        cfg_w0 <= parser_w0;
                        cfg_w1 <= parser_w1;
                        cfg_w2 <= parser_w2;
                        cfg_w3 <= parser_w3;
                        cfg_w4 <= parser_w4;
                        cfg_w5 <= parser_w5;
                        cfg_w6 <= parser_w6;
                        cfg_w7 <= parser_w7;
                        state <= S_PIPE_REQ;
                    end else if (parser_error_valid) begin
                        error_valid <= 1'b1;
                        error_code <= parser_error_code;
                        error_desc_id <= parser_error_desc_id;
                        error_addr <= parser_error_addr;
                        state <= S_DRAIN;
                    end
                end
                S_PIPE_REQ: begin
                    if (pipe_start_ready)
                        state <= S_PIPE_WAIT;
                end
                S_PIPE_WAIT: begin
                    if (pipe_done_valid)
                        state <= S_DONE;
                    else if (pipe_error_valid) begin
                        error_valid <= 1'b1;
                        error_code <= pipe_error_code;
                        error_desc_id <= cfg_w5[31:16];
                        error_addr <= pipe_error_addr;
                        state <= S_DRAIN;
                    end
                end
                S_DONE: begin
                    done_valid <= 1'b1;
                    done_desc_id <= cfg_w5[31:16];
                    done_chain <= cfg_w5[5];
                    completed_desc_id <= cfg_w5[31:16];
                    state <= S_NEXT;
                end
                S_NEXT: begin
                    if (cfg_w5[5]) begin
                        busy <= 1'b0;
                        state <= S_IDLE;
                    end else begin
                        current_desc_addr <= cfg_w6;
                        chain_count <= chain_count + 1'b1;
                        state <= S_PARSE_REQ;
                    end
                end
                S_DRAIN: begin
                    if (!parser_busy && !pipe_busy) begin
                        busy <= 1'b0;
                        state <= S_IDLE;
                    end
                end
            endcase

            if (abort) begin
                q_valid[0] <= 1'b0;
                q_valid[1] <= 1'b0;
                if (state != S_IDLE || busy) begin
                    error_valid <= 1'b1;
                    error_code <= ERR_ABORTED;
                    error_desc_id <= cfg_w5[31:16];
                    error_addr <= current_desc_addr;
                    busy <= 1'b1;
                    state <= S_DRAIN;
                end
            end
        end
    end
endmodule
