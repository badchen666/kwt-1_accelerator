// Serialize each aligned 32-byte DMA request into 32-bit sysbus accesses.
// Zero-mask write words are skipped without spending a sysbus cycle. The
// DMA-facing protocol is unchanged; all remaining latency is exposed by ready.
module dma_sram_adapter #(
    parameter SRAM_SIZE = 32'd524288
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         mem_rd_req_valid,
    output wire         mem_rd_req_ready,
    input  wire [31:0]  mem_rd_req_addr,
    input  wire [7:0]   mem_rd_req_tag,
    input  wire         mem_rd_req_last,
    output reg          mem_rd_resp_valid,
    output wire [255:0] mem_rd_resp_data,
    output reg  [7:0]   mem_rd_resp_tag,
    output reg          mem_rd_resp_last,
    output wire         rd_error_valid,
    output wire [31:0]  rd_error_addr,

    input  wire         mem_wr_req_valid,
    output wire         mem_wr_req_ready,
    input  wire [31:0]  mem_wr_req_addr,
    input  wire [255:0] mem_wr_req_data,
    input  wire [31:0]  mem_wr_req_strb,
    output wire         wr_error_valid,
    output wire [31:0]  wr_error_addr,

    output wire         sysbus_cmd_valid,
    input  wire         sysbus_cmd_ready,
    output wire         sysbus_cmd_read,
    output wire [31:0]  sysbus_cmd_addr,
    output wire [31:0]  sysbus_cmd_wdata,
    output wire [3:0]   sysbus_cmd_wmask,
    input  wire         sysbus_rsp_valid,
    output wire         sysbus_rsp_ready,
    input  wire [31:0]  sysbus_rsp_rdata,
    input  wire         sysbus_rsp_err
);
    reg         busy;
    reg         is_write;
    reg [31:0]  base_addr;
    reg [255:0] write_data;
    reg [31:0]  write_strb;
    reg [255:0] read_data;
    reg [7:0]   issue_pending;
    reg [3:0]   issue_count;
    reg [3:0]   response_count;
    reg [3:0]   response_total;
    reg         response_error;
    reg [2:0]   issue_word;

    function automatic [3:0] count_pending(input [7:0] pending);
        integer i;
        begin
            count_pending = 4'd0;
            for (i = 0; i < 8; i = i + 1)
                count_pending = count_pending + {3'd0, pending[i]};
        end
    endfunction

    wire [7:0] mem_wr_word_valid = {
        |mem_wr_req_strb[31:28], |mem_wr_req_strb[27:24],
        |mem_wr_req_strb[23:20], |mem_wr_req_strb[19:16],
        |mem_wr_req_strb[15:12], |mem_wr_req_strb[11:8],
        |mem_wr_req_strb[7:4],   |mem_wr_req_strb[3:0]
    };

    always @* begin
        if      (issue_pending[0]) issue_word = 3'd0;
        else if (issue_pending[1]) issue_word = 3'd1;
        else if (issue_pending[2]) issue_word = 3'd2;
        else if (issue_pending[3]) issue_word = 3'd3;
        else if (issue_pending[4]) issue_word = 3'd4;
        else if (issue_pending[5]) issue_word = 3'd5;
        else if (issue_pending[6]) issue_word = 3'd6;
        else                       issue_word = 3'd7;
    end

    wire rd_aligned = mem_rd_req_addr[4:0] == 5'd0;
    wire wr_aligned = mem_wr_req_addr[4:0] == 5'd0;
    wire rd_in_range = mem_rd_req_addr <= SRAM_SIZE - 32'd32;
    wire wr_in_range = mem_wr_req_addr <= SRAM_SIZE - 32'd32;
    wire rd_legal = rd_aligned && rd_in_range;
    wire wr_legal = wr_aligned && wr_in_range;
    wire rd_fire = mem_rd_req_valid && mem_rd_req_ready && rd_legal;
    wire wr_fire = mem_wr_req_valid && mem_wr_req_ready && wr_legal;

    assign mem_rd_req_ready = !busy;
    assign mem_wr_req_ready = !busy && !mem_rd_req_valid;
    wire response_done = sysbus_rsp_valid && sysbus_rsp_ready &&
                         response_count == response_total - 1'b1;
    assign rd_error_valid = (mem_rd_req_valid && mem_rd_req_ready && !rd_legal) ||
                            (response_done && !is_write && (response_error || sysbus_rsp_err));
    assign wr_error_valid = (mem_wr_req_valid && mem_wr_req_ready && !wr_legal) ||
                            (response_done && is_write && (response_error || sysbus_rsp_err));
    assign rd_error_addr = mem_rd_req_valid && !rd_legal ? mem_rd_req_addr : base_addr;
    assign wr_error_addr = mem_wr_req_valid && !wr_legal ? mem_wr_req_addr : base_addr;

    assign sysbus_cmd_valid = busy && |issue_pending;
    assign sysbus_cmd_read = !is_write;
    assign sysbus_cmd_addr = base_addr + {27'd0, issue_word, 2'b00};
    assign sysbus_cmd_wdata = write_data[issue_word*32 +: 32];
    assign sysbus_cmd_wmask = write_strb[issue_word*4 +: 4];
    assign sysbus_rsp_ready = busy;
    assign mem_rd_resp_data = read_data;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0;
            is_write <= 1'b0;
            base_addr <= 32'd0;
            write_data <= 256'd0;
            write_strb <= 32'd0;
            read_data <= 256'd0;
            issue_pending <= 8'd0;
            issue_count <= 4'd0;
            response_count <= 4'd0;
            response_total <= 4'd0;
            response_error <= 1'b0;
            mem_rd_resp_valid <= 1'b0;
            mem_rd_resp_tag <= 8'd0;
            mem_rd_resp_last <= 1'b0;
        end else begin
            mem_rd_resp_valid <= 1'b0;
            if (rd_fire || wr_fire || response_done)
                response_error <= 1'b0;

            if (rd_fire) begin
                busy <= 1'b1;
                is_write <= 1'b0;
                base_addr <= mem_rd_req_addr;
                issue_pending <= 8'hff;
                issue_count <= 4'd0;
                response_count <= 4'd0;
                response_total <= 4'd8;
                mem_rd_resp_tag <= mem_rd_req_tag;
                mem_rd_resp_last <= mem_rd_req_last;
            end else if (wr_fire) begin
                busy <= |mem_wr_word_valid;
                is_write <= 1'b1;
                base_addr <= mem_wr_req_addr;
                write_data <= mem_wr_req_data;
                write_strb <= mem_wr_req_strb;
                issue_pending <= mem_wr_word_valid;
                issue_count <= 4'd0;
                response_count <= 4'd0;
                response_total <= count_pending(mem_wr_word_valid);
            end

            if (sysbus_cmd_valid && sysbus_cmd_ready) begin
                issue_pending[issue_word] <= 1'b0;
                issue_count <= issue_count + 1'b1;
            end

            if (sysbus_rsp_valid && sysbus_rsp_ready) begin
                if (!is_write)
                    read_data[response_count[2:0]*32 +: 32] <= sysbus_rsp_rdata;
                if (sysbus_rsp_err)
                    response_error <= 1'b1;
                response_count <= response_count + 1'b1;
                if (response_done) begin
                    busy <= 1'b0;
                    issue_pending <= 8'd0;
                    issue_count <= 4'd0;
                    response_count <= 4'd0;
                    response_total <= 4'd0;
                    if (!is_write)
                        mem_rd_resp_valid <= 1'b1;
                end
            end
        end
    end
endmodule
