// Synthesis/simulation SRAM adapter for the two Softmax vector FIFOs.
// Reads are rising-edge synchronous. Writes commit on the following falling
// edge, matching the externally visible behavior of the original posedge array.
module softmax_sram_1r1w #(
    parameter WIDTH = 64,
    parameter DEPTH = 160,
    parameter ADDR_W = 8
) (
    input  wire                 clk,
    input  wire                 read_en,
    input  wire [ADDR_W-1:0]    read_address,
    output wire [WIDTH-1:0]     read_data,
    input  wire                 write_en,
    input  wire [ADDR_W-1:0]    write_address,
    input  wire [WIDTH-1:0]     write_data
);
    localparam integer BANKS = (DEPTH + 127) / 128;
    localparam integer LANES = (WIDTH + 15) / 16;
    localparam integer BANK_W = (BANKS <= 1) ? 1 : $clog2(BANKS);
    wire write_clock = ~clk;
    // Capture the complete write request at the same rising edge used by the
    // behavioral array.  The falling-edge macro write therefore sees stable
    // request signals even when the upstream state changes after that edge.
    reg write_en_q;
    reg [ADDR_W-1:0] write_address_q;
    reg [WIDTH-1:0] write_data_q;
    always @(posedge clk) begin
        write_en_q <= write_en;
        if (write_en) begin
            write_address_q <= write_address;
            write_data_q <= write_data;
        end
    end
    wire [LANES*16-1:0] padded_data = {{(LANES*16-WIDTH){1'b0}}, write_data_q};
    wire [LANES*16-1:0] bank_data [0:BANKS-1];
    reg [BANK_W-1:0] read_bank;
    always @(posedge clk) begin
        if (read_en) read_bank <= read_address / 128;
    end
    assign read_data = bank_data[read_bank][WIDTH-1:0];

    genvar bank, lane;
    generate
        for (bank = 0; bank < BANKS; bank = bank + 1) begin : g_bank
            wire rd = read_en && (read_address / 128 == bank);
            wire wr = write_en_q && (write_address_q / 128 == bank);
            wire [6:0] ra = read_address[6:0];
            wire [6:0] wa = write_address_q[6:0];
            for (lane = 0; lane < LANES; lane = lane + 1) begin : g_lane
                RAMTP128X16 u_ram (
                    .QA(bank_data[bank][lane*16 +: 16]),
                    .CLKA(clk), .CENA(!rd), .AA(ra),
                    .CLKB(write_clock), .CENB(!wr), .WENB(16'd0),
                    .AB(wa), .DB(padded_data[lane*16 +: 16]),
                    .EMAA(3'd2), .EMAB(3'd2), .RET1N(1'b1), .COLLDISN(1'b1)
                );
            end
        end
    endgenerate
endmodule
