// Sole external access point for the 512 KiB shared SRAM.
// Both clients use a 32-bit ready/valid sysbus with in-order responses.
module shared_sram_sysbus_bridge #(
    parameter SRAM_SIZE = 32'd524288
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        dma_sysbus_cmd_valid,
    output wire        dma_sysbus_cmd_ready,
    input  wire        dma_sysbus_cmd_read,
    input  wire [31:0] dma_sysbus_cmd_addr,
    input  wire [31:0] dma_sysbus_cmd_wdata,
    input  wire [3:0]  dma_sysbus_cmd_wmask,
    output wire        dma_sysbus_rsp_valid,
    input  wire        dma_sysbus_rsp_ready,
    output wire [31:0] dma_sysbus_rsp_rdata,
    output wire        dma_sysbus_rsp_err,

    input  wire        host_sysbus_cmd_valid,
    output wire        host_sysbus_cmd_ready,
    input  wire        host_sysbus_cmd_read,
    input  wire [31:0] host_sysbus_cmd_addr,
    input  wire [31:0] host_sysbus_cmd_wdata,
    input  wire [3:0]  host_sysbus_cmd_wmask,
    output wire        host_sysbus_rsp_valid,
    input  wire        host_sysbus_rsp_ready,
    output wire [31:0] host_sysbus_rsp_rdata,
    output wire        host_sysbus_rsp_err
);
    reg        rsp_valid;
    reg        rsp_owner;
    reg        rsp_read;
    reg        rsp_read_legal;
    reg        rsp_err;
    reg [1:0]  rsp_word;

    wire selected_rsp_ready = rsp_owner ? host_sysbus_rsp_ready : dma_sysbus_rsp_ready;
    wire response_slot_free = !rsp_valid || selected_rsp_ready;
    wire select_dma = dma_sysbus_cmd_valid;
    wire selected_valid = select_dma ? dma_sysbus_cmd_valid : host_sysbus_cmd_valid;
    wire selected_read = select_dma ? dma_sysbus_cmd_read : host_sysbus_cmd_read;
    wire [31:0] selected_addr = select_dma ? dma_sysbus_cmd_addr : host_sysbus_cmd_addr;
    wire [31:0] selected_wdata = select_dma ? dma_sysbus_cmd_wdata : host_sysbus_cmd_wdata;
    wire [3:0] selected_wmask = select_dma ? dma_sysbus_cmd_wmask : host_sysbus_cmd_wmask;
    wire selected_ready = selected_valid && response_slot_free;
    wire selected_legal = selected_addr[1:0] == 2'b00 && selected_addr <= SRAM_SIZE - 32'd4;
    wire selected_fire = selected_valid && selected_ready;

    assign dma_sysbus_cmd_ready = select_dma && response_slot_free;
    assign host_sysbus_cmd_ready = !select_dma && response_slot_free;
    assign dma_sysbus_rsp_valid = rsp_valid && !rsp_owner;
    assign host_sysbus_rsp_valid = rsp_valid && rsp_owner;
    assign dma_sysbus_rsp_err = rsp_err;
    assign host_sysbus_rsp_err = rsp_err;

    wire sram_r0_en = selected_fire && selected_read && selected_legal;
    wire sram_w0_en = selected_fire && !selected_read && selected_legal;
    wire [14:0] sram_addr = selected_addr[18:4];
    wire [127:0] sram_wdata = {4{selected_wdata}};
    wire [15:0] sram_wstrb = {12'd0, selected_wmask} << {selected_addr[3:2], 2'b00};
    wire [127:0] sram_rdata;
    wire unused_r0_ready, unused_r1_ready, unused_w0_ready, unused_w1_ready;
    wire [127:0] unused_r1_rdata;

    // This is the only shared-SRAM macro/model instance in the integrated design.
    shared_sram_512kbyte u_shared_sram (
        .clk(clk),
        .r0_en(sram_r0_en), .r0_ready(unused_r0_ready),
        .r0_addr(sram_addr), .r0_rdata(sram_rdata),
        .r1_en(1'b0), .r1_ready(unused_r1_ready),
        .r1_addr(15'd0), .r1_rdata(unused_r1_rdata),
        .w0_en(sram_w0_en), .w0_ready(unused_w0_ready),
        .w0_addr(sram_addr), .w0_wdata(sram_wdata), .w0_wstrb(sram_wstrb),
        .w1_en(1'b0), .w1_ready(unused_w1_ready),
        .w1_addr(15'd0), .w1_wdata(128'd0), .w1_wstrb(16'd0)
    );

    wire [31:0] read_data = rsp_read_legal ? sram_rdata[rsp_word*32 +: 32] : 32'd0;
    assign dma_sysbus_rsp_rdata = read_data;
    assign host_sysbus_rsp_rdata = read_data;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rsp_valid <= 1'b0;
            rsp_owner <= 1'b0;
            rsp_read <= 1'b0;
            rsp_read_legal <= 1'b0;
            rsp_err <= 1'b0;
            rsp_word <= 2'd0;
        end else begin
            if (rsp_valid && selected_rsp_ready)
                rsp_valid <= 1'b0;
            if (selected_fire) begin
                rsp_valid <= 1'b1;
                rsp_owner <= !select_dma;
                rsp_read <= selected_read;
                rsp_read_legal <= selected_read && selected_legal;
                rsp_err <= !selected_legal;
                rsp_word <= selected_addr[3:2];
            end
        end
    end

    // Keep the response type explicit for waveform/protocol audits.
    wire unused_rsp_read = rsp_read;
endmodule
