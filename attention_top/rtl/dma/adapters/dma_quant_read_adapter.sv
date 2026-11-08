// Expand one quantizer block-read request into four 32-byte SRAM beats.
// Two independent buffer contexts permit responses to interleave by buffer.
module dma_quant_read_adapter (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         q_rd_req_valid,
    output wire         q_rd_req_ready,
    input  wire [31:0]  q_rd_req_addr,
    input  wire         q_rd_req_buffer,

    output wire         q_rd_resp_valid,
    input  wire         q_rd_resp_ready,
    output wire [255:0] q_rd_resp_data,
    output wire         q_rd_resp_buffer,
    output wire         q_rd_resp_last,

    output wire         mem_rd_req_valid,
    input  wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire [7:0]   mem_rd_req_tag,
    output wire         mem_rd_req_last,
    output wire         mem_rd_req_buffer,
    output wire [1:0]   mem_rd_req_priority,
    output wire         mem_rd_req_credit,

    input  wire         mem_rd_resp_valid,
    input  wire [255:0] mem_rd_resp_data,
    input  wire [7:0]   mem_rd_resp_tag,
    input  wire         mem_rd_resp_last,
    input  wire [1:0]   cfg_priority,
    output reg          protocol_error
);
    reg         active [0:1];
    reg [31:0]  base_addr [0:1];
    reg [1:0]   beat [0:1];
    reg         turn;
    wire        selected;
    wire        selected_valid;
    wire        q_req_fire;
    wire        mem_req_fire;
    integer     i;

    // Alternate beats when both buffers are active; otherwise drain the sole
    // active buffer continuously.  R2 preserves custom tag bit 4 in responses.
    assign selected = active[turn] ? turn : ~turn;
    assign selected_valid = active[0] || active[1];
    assign q_rd_req_ready = !active[q_rd_req_buffer];
    assign q_req_fire = q_rd_req_valid && q_rd_req_ready;

    assign mem_rd_req_valid = selected_valid;
    assign mem_rd_req_addr = base_addr[selected] + {27'd0, beat[selected], 5'd0};
    assign mem_rd_req_buffer = selected;
    assign mem_rd_req_tag = {3'd0, selected, 4'd0};
    assign mem_rd_req_last = beat[selected] == 2'd3;
    assign mem_rd_req_priority = cfg_priority;
    assign mem_rd_req_credit = 1'b1;
    assign mem_req_fire = mem_rd_req_valid && mem_rd_req_ready;

    assign q_rd_resp_valid = mem_rd_resp_valid;
    assign q_rd_resp_data = mem_rd_resp_data;
    assign q_rd_resp_buffer = mem_rd_resp_tag[4];
    assign q_rd_resp_last = mem_rd_resp_last;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            turn <= 1'b0;
            protocol_error <= 1'b0;
            for (i = 0; i < 2; i = i + 1) begin
                active[i] <= 1'b0;
                base_addr[i] <= 32'd0;
                beat[i] <= 2'd0;
            end
        end else begin
            if (q_req_fire) begin
                active[q_rd_req_buffer] <= 1'b1;
                base_addr[q_rd_req_buffer] <= q_rd_req_addr;
                beat[q_rd_req_buffer] <= 2'd0;
                turn <= ~q_rd_req_buffer;
            end
            if (mem_req_fire) begin
                turn <= ~selected;
                if (beat[selected] == 2'd3) begin
                    active[selected] <= 1'b0;
                    beat[selected] <= 2'd0;
                end else begin
                    beat[selected] <= beat[selected] + 1'b1;
                end
            end
            // Shared-SRAM responses cannot be backpressured.  A violation is
            // made visible instead of silently discarding a quantizer beat.
            if (mem_rd_resp_valid && !q_rd_resp_ready)
                protocol_error <= 1'b1;
        end
    end
endmodule
