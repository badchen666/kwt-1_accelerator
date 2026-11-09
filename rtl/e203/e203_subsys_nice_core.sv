// E203 custom-3 NICE to Encoder task-sequencer CSR bridge.
// funct3=7: DOORBELL, rs1 is the shared-SRAM descriptor base.
// funct3=5: STATUS, rd receives {error_code, stage, error, done, busy}.
module e203_subsys_nice_core (
    input  wire        nice_clk,
    input  wire        nice_rst_n,
    output wire        nice_active,
    output wire        nice_mem_holdup,
    input  wire        nice_req_valid,
    output wire        nice_req_ready,
    input  wire [31:0] nice_req_inst,
    input  wire [31:0] nice_req_rs1,
    input  wire [31:0] nice_req_rs2,
    output wire        nice_rsp_valid,
    input  wire        nice_rsp_ready,
    output wire [31:0] nice_rsp_rdat,
    output wire        nice_rsp_err,
    output wire        nice_icb_cmd_valid,
    input  wire        nice_icb_cmd_ready,
    output wire [31:0] nice_icb_cmd_addr,
    output wire        nice_icb_cmd_read,
    output wire [31:0] nice_icb_cmd_wdata,
    output wire [1:0]  nice_icb_cmd_size,
    input  wire        nice_icb_rsp_valid,
    output wire        nice_icb_rsp_ready,
    input  wire [31:0] nice_icb_rsp_rdata,
    input  wire        nice_icb_rsp_err
);
    localparam ST_IDLE = 3'd0;
    localparam ST_CMD  = 3'd1;
    localparam ST_RSP  = 3'd2;
    localparam ST_REPLY = 3'd3;

    reg [2:0] state;
    reg [31:0] result;
    reg response_error;
    reg request_read;
    reg [31:0] request_data;

    wire custom3 = nice_req_inst[6:0] == 7'h7b;
    wire doorbell = custom3 && nice_req_inst[14:12] == 3'd7 &&
                    nice_req_inst[31:25] == 7'd0;
    wire status = custom3 && nice_req_inst[14:12] == 3'd5 &&
                  nice_req_inst[31:25] == 7'd0;

    assign nice_req_ready = state == ST_IDLE;
    assign nice_active = state != ST_IDLE;
    assign nice_mem_holdup = state == ST_CMD || state == ST_RSP;
    assign nice_rsp_valid = state == ST_REPLY;
    assign nice_rsp_rdat = result;
    assign nice_rsp_err = response_error;

    assign nice_icb_cmd_valid = state == ST_CMD;
    // These addresses are routed by the E203 LSU to its external mem ICB.
    assign nice_icb_cmd_addr = request_read ? 32'ha007ffe4 : 32'ha007ffe0;
    assign nice_icb_cmd_read = request_read;
    assign nice_icb_cmd_wdata = request_data;
    assign nice_icb_cmd_size = 2'd2;
    assign nice_icb_rsp_ready = state == ST_RSP;

    always @(posedge nice_clk or negedge nice_rst_n) begin
        if (!nice_rst_n) begin
            state <= ST_IDLE;
            result <= 32'd0;
            response_error <= 1'b0;
            request_read <= 1'b0;
            request_data <= 32'd0;
        end else begin
            case (state)
                ST_IDLE: begin
                    if (nice_req_valid) begin
                        result <= 32'd0;
                        response_error <= 1'b0;
                        if (doorbell || status) begin
                            request_read <= status;
                            request_data <= doorbell ? nice_req_rs1 : 32'd0;
                            state <= ST_CMD;
                        end else begin
                            result <= 32'd16;
                            response_error <= 1'b1;
                            state <= ST_REPLY;
                        end
                    end
                end
                ST_CMD: begin
                    if (nice_icb_cmd_ready) state <= ST_RSP;
                end
                ST_RSP: begin
                    if (nice_icb_rsp_valid) begin
                        result <= nice_icb_rsp_rdata;
                        response_error <= nice_icb_rsp_err;
                        state <= ST_REPLY;
                    end
                end
                ST_REPLY: begin
                    if (nice_rsp_ready) state <= ST_IDLE;
                end
                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
