// 512 KiB four-bank shared SRAM.
//
// Organization:
//   - 4 banks x 128 KiB.
//   - Each bank: 8192 entries x 128 bits (16 bytes), 1R1W.
//   - Two independent 16-byte read channels and two independent 16-byte
//     write channels. Aggregate bandwidth: 32 B/cycle read + 32 B/cycle write.
//   - Addresses number 16-byte entries, matching the original SRAM interface.
//     addr[1:0] selects the bank; addr[14:2] is the bank-internal index.
//   - A 32-byte access uses both channels with consecutive addresses.
//
// Arbitration and timing:
//   - Channel 0 has priority. Channel 1 is back-pressured when both channels
//     of the same direction target the same bank. Reads and writes do not
//     contend with each other because every bank has independent R/W ports.
//   - Accepted reads have one-cycle latency. Disabled or stalled read channels
//     hold their previous read data.
//   - Read-during-write to the same address returns old data (read-first).
//   - Byte write enables are independently supported on each write channel.
//
// This is a behavioral memory model. Physical SRAM macros and the global
// routing/arbitration logic are implementation choices for later synthesis.

module shared_sram_512kbyte (
    input  wire         clk,

    input  wire         r0_en,
    output wire         r0_ready,
    input  wire [14:0]  r0_addr,
    output reg  [127:0] r0_rdata,

    input  wire         r1_en,
    output wire         r1_ready,
    input  wire [14:0]  r1_addr,
    output reg  [127:0] r1_rdata,

    input  wire         w0_en,
    output wire         w0_ready,
    input  wire [14:0]  w0_addr,
    input  wire [127:0] w0_wdata,
    input  wire [15:0]  w0_wstrb,

    input  wire         w1_en,
    output wire         w1_ready,
    input  wire [14:0]  w1_addr,
    input  wire [127:0] w1_wdata,
    input  wire [15:0]  w1_wstrb
);

    reg [127:0] bank0_mem [0:8191];
    reg [127:0] bank1_mem [0:8191];
    reg [127:0] bank2_mem [0:8191];
    reg [127:0] bank3_mem [0:8191];

    wire [1:0] r0_bank = r0_addr[1:0];
    wire [1:0] r1_bank = r1_addr[1:0];
    wire [1:0] w0_bank = w0_addr[1:0];
    wire [1:0] w1_bank = w1_addr[1:0];

    wire [12:0] r0_index = r0_addr[14:2];
    wire [12:0] r1_index = r1_addr[14:2];
    wire [12:0] w0_index = w0_addr[14:2];
    wire [12:0] w1_index = w1_addr[14:2];

    assign r0_ready = 1'b1;
    assign r1_ready = !r0_en || (r1_bank != r0_bank);
    assign w0_ready = 1'b1;
    assign w1_ready = !w0_en || (w1_bank != w0_bank);

    integer byte_lane;
    always @(posedge clk) begin
        // Nonblocking assignments preserve old-data read-first behavior,
        // including a read and write to the same bank and address.
        if (r0_en && r0_ready) begin
            case (r0_bank)
                2'd0: r0_rdata <= bank0_mem[r0_index];
                2'd1: r0_rdata <= bank1_mem[r0_index];
                2'd2: r0_rdata <= bank2_mem[r0_index];
                default: r0_rdata <= bank3_mem[r0_index];
            endcase
        end

        if (r1_en && r1_ready) begin
            case (r1_bank)
                2'd0: r1_rdata <= bank0_mem[r1_index];
                2'd1: r1_rdata <= bank1_mem[r1_index];
                2'd2: r1_rdata <= bank2_mem[r1_index];
                default: r1_rdata <= bank3_mem[r1_index];
            endcase
        end

        if (w0_en && w0_ready) begin
            case (w0_bank)
                2'd0: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w0_wstrb[byte_lane])
                            bank0_mem[w0_index][byte_lane*8 +: 8] <= w0_wdata[byte_lane*8 +: 8];
                end
                2'd1: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w0_wstrb[byte_lane])
                            bank1_mem[w0_index][byte_lane*8 +: 8] <= w0_wdata[byte_lane*8 +: 8];
                end
                2'd2: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w0_wstrb[byte_lane])
                            bank2_mem[w0_index][byte_lane*8 +: 8] <= w0_wdata[byte_lane*8 +: 8];
                end
                default: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w0_wstrb[byte_lane])
                            bank3_mem[w0_index][byte_lane*8 +: 8] <= w0_wdata[byte_lane*8 +: 8];
                end
            endcase
        end

        if (w1_en && w1_ready) begin
            case (w1_bank)
                2'd0: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w1_wstrb[byte_lane])
                            bank0_mem[w1_index][byte_lane*8 +: 8] <= w1_wdata[byte_lane*8 +: 8];
                end
                2'd1: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w1_wstrb[byte_lane])
                            bank1_mem[w1_index][byte_lane*8 +: 8] <= w1_wdata[byte_lane*8 +: 8];
                end
                2'd2: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w1_wstrb[byte_lane])
                            bank2_mem[w1_index][byte_lane*8 +: 8] <= w1_wdata[byte_lane*8 +: 8];
                end
                default: begin
                    for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1)
                        if (w1_wstrb[byte_lane])
                            bank3_mem[w1_index][byte_lane*8 +: 8] <= w1_wdata[byte_lane*8 +: 8];
                end
            endcase
        end
    end

endmodule
