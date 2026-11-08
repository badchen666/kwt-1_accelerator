// E203 NICE to DMA control adapter.
// Custom-3 R-type instructions, funct7=0:
//   funct3=7 DOORBELL: rd, rs1=descriptor address, rs2[1:0]=priority
//   funct3=5 STATUS:   rd, rs1=0 summary, 1 IDs, 2 error address
//   funct3=4 ABORT:    rd, abort current/queued DMA work
//   funct3=6 CLEAR:    rd, rs1[1] clears done, rs1[2] clears error/aborted
// funct3[14:12] also encode E203 rd/rs1/rs2 operand requirements.
// No NICE memory channel is used; matrix data never crosses this interface.
module e203_nice_dma_adapter (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         nice_req_valid,
    output wire         nice_req_ready,
    input  wire [31:0]  nice_req_inst,
    input  wire [31:0]  nice_req_rs1,
    input  wire [31:0]  nice_req_rs2,
    output reg          nice_rsp_valid,
    input  wire         nice_rsp_ready,
    output reg  [31:0]  nice_rsp_rdat,
    output reg          nice_rsp_err,
    output wire         nice_active,
    output wire         nice_mem_holdup,

    output wire         dma_cmd_valid,
    input  wire         dma_cmd_ready,
    output wire [31:0]  dma_cmd_desc_addr,
    output wire [1:0]   dma_cmd_priority,
    output wire         dma_cmd_abort,
    input  wire         dma_busy,
    input  wire         dma_done_valid,
    input  wire [15:0]  dma_done_desc_id,
    input  wire         dma_done_chain,
    input  wire         dma_error_valid,
    input  wire [7:0]   dma_error_code,
    input  wire [15:0]  dma_error_desc_id,
    input  wire [31:0]  dma_error_addr,
    input  wire [15:0]  dma_completed_desc_id,

    input  wire         irq_enable,
    output wire         irq,
    output wire         done_pending,
    output wire         error_pending,
    output wire         abort_pending
);
    localparam OP_DOORBELL = 3'd7;
    localparam OP_STATUS   = 3'd5;
    localparam OP_ABORT    = 3'd4;
    localparam OP_CLEAR    = 3'd6;
    localparam ERR_ABORTED = 8'h08;

    reg done_seen, done_chain_seen;
    reg [15:0] done_id_seen;
    reg error_seen, abort_seen;
    reg [7:0] error_code_seen;
    reg [15:0] error_id_seen;
    reg [31:0] error_addr_seen;

    wire opcode_valid = nice_req_inst[6:0] == 7'h7b;
    wire funct7_valid = nice_req_inst[31:25] == 7'd0;
    wire [2:0] operation = nice_req_inst[14:12];
    wire op_doorbell = opcode_valid && funct7_valid && operation == OP_DOORBELL;
    wire op_status = opcode_valid && funct7_valid && operation == OP_STATUS;
    wire op_abort = opcode_valid && funct7_valid && operation == OP_ABORT;
    wire op_clear = opcode_valid && funct7_valid && operation == OP_CLEAR;
    wire op_known = op_doorbell || op_status || op_abort || op_clear;
    wire status_addr_valid = nice_req_rs1 <= 32'd2;
    wire request_is_cmd = op_doorbell || op_abort;
    wire req_fire = nice_req_valid && nice_req_ready;
    wire rsp_fire = nice_rsp_valid && nice_rsp_ready;

    // A doorbell is acknowledged only when the DMA command queue accepts it.
    // Status/clear/illegal operations acknowledge without waiting for DMA done.
    assign nice_req_ready = !nice_rsp_valid &&
                            (request_is_cmd ? dma_cmd_ready : 1'b1);
    assign dma_cmd_valid = nice_req_valid && !nice_rsp_valid && request_is_cmd;
    assign dma_cmd_desc_addr = nice_req_rs1;
    assign dma_cmd_priority = nice_req_rs2[1:0];
    assign dma_cmd_abort = op_abort;

    assign nice_active = nice_req_valid || nice_rsp_valid;
    assign nice_mem_holdup = 1'b0;
    assign done_pending = done_seen;
    assign error_pending = error_seen;
    assign abort_pending = abort_seen;
    assign irq = irq_enable && (done_seen || error_seen);

    wire [15:0] summary_event_id = error_seen ? error_id_seen : done_id_seen;
    wire [31:0] status_summary = {summary_event_id, error_code_seen,
                                  3'd0, done_chain_seen, abort_seen,
                                  error_seen, done_seen, dma_busy};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            nice_rsp_valid <= 1'b0;
            nice_rsp_rdat <= 32'd0;
            nice_rsp_err <= 1'b0;
            done_seen <= 1'b0;
            done_chain_seen <= 1'b0;
            done_id_seen <= 16'd0;
            error_seen <= 1'b0;
            abort_seen <= 1'b0;
            error_code_seen <= 8'd0;
            error_id_seen <= 16'd0;
            error_addr_seen <= 32'd0;
        end else begin
            if (rsp_fire)
                nice_rsp_valid <= 1'b0;

            // Explicit status clear; a simultaneous hardware event below wins.
            if (req_fire && op_clear) begin
                if (nice_req_rs1[1]) begin
                    done_seen <= 1'b0;
                    done_chain_seen <= 1'b0;
                end
                if (nice_req_rs1[2]) begin
                    error_seen <= 1'b0;
                    abort_seen <= 1'b0;
                    error_code_seen <= 8'd0;
                end
            end

            if (req_fire) begin
                nice_rsp_valid <= 1'b1;
                nice_rsp_rdat <= 32'd0;
                nice_rsp_err <= 1'b0;
                if (!op_known || (op_status && !status_addr_valid)) begin
                    nice_rsp_err <= 1'b1;
                end else if (op_status) begin
                    case (nice_req_rs1)
                        32'd0: nice_rsp_rdat <= status_summary;
                        32'd1: nice_rsp_rdat <= {error_id_seen, done_id_seen};
                        32'd2: nice_rsp_rdat <= error_addr_seen;
                        default: begin
                            nice_rsp_rdat <= 32'd0;
                            nice_rsp_err <= 1'b1;
                        end
                    endcase
                end
            end

            if (dma_done_valid) begin
                done_seen <= 1'b1;
                done_chain_seen <= dma_done_chain;
                done_id_seen <= dma_done_desc_id;
            end
            if (dma_error_valid) begin
                error_seen <= 1'b1;
                abort_seen <= dma_error_code == ERR_ABORTED;
                error_code_seen <= dma_error_code;
                error_id_seen <= dma_error_desc_id;
                error_addr_seen <= dma_error_addr;
            end
        end
    end

    // Completed ID is part of the DMA interface contract.  The sticky done ID
    // above is the architected query value; this input is intentionally not
    // allowed to overwrite it in cycles without a completion event.
    wire unused_completed_desc_id = &{1'b0, dma_completed_desc_id};
endmodule
