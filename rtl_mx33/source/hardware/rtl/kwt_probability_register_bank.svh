`timescale 1ns/1ps
// Two physical storage pieces with the same single-port transaction timing.
module kwt_probability_register_bank(
    input wire clk, read_en,
    input wire [4:0] read_address,
    output wire [16:0] read_data,
    input wire write_en,
    input wire [4:0] write_address,
    input wire [16:0] write_data, write_mask
);
    reg [31:0] high_bits;
    reg read_high;
    pipeline_sram_1r1w #(.WIDTH(16), .DEPTH(32), .DUAL_PORT(0)) low_bits(
        .clk(clk), .read_en(read_en), .read_address(read_address),
        .read_data(read_data[15:0]), .write_en(write_en),
        .write_address(write_address), .write_data(write_data[15:0]),
        .write_mask(write_mask[15:0])
    );
    always @(posedge clk) begin
        if (read_en) read_high <= high_bits[read_address];
        if (write_en && write_mask[16]) high_bits[write_address] <= write_data[16];
    end
    assign read_data[16] = read_high;
`ifndef SYNTHESIS
    always @(posedge clk)
        if (read_en && write_en) $fatal(1, "Probability bank has two owners");
`endif
endmodule
