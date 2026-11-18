// Synthesis/power-only SRAM macro organization for the contest system model.
// The functional RTL simulation continues to use the proven behavioral arrays.
// All macros are TT, 1.10 V, 25 C; EMA=2 matches the existing SRAM wrappers.

module sirv_gnrl_ram #(
    parameter DP=32, DW=32, FORCE_X2ZERO=1, MW=4, AW=15
) (
    input wire sd, input wire ds, input wire ls, input wire rst_n,
    input wire clk, input wire cs, input wire we,
    input wire [AW-1:0] addr, input wire [DW-1:0] din,
    input wire [MW-1:0] wem, output wire [DW-1:0] dout
);
    localparam DEPTH_SEGMENTS = DP/4096;
    localparam WIDTH_SEGMENTS = DW/16;
    wire [DW-1:0] q_by_depth [0:DEPTH_SEGMENTS-1];
    reg [AW-1:0] addr_r;
    always @(posedge clk) if (cs && !we) addr_r <= addr;
    genvar d, w, b;
    generate
        if ((DP == 8192 && DW == 64 && AW == 13 && MW == 8) ||
            (DP == 16384 && DW == 32 && AW == 14 && MW == 4)) begin: supported_tcm
            for (d=0; d<DEPTH_SEGMENTS; d=d+1) begin: depth
                for (w=0; w<WIDTH_SEGMENTS; w=w+1) begin: width
                    wire selected = cs && (addr[AW-1:12] == d);
                    wire [15:0] wen;
                    for (b=0; b<16; b=b+1) begin: write_bits
                        assign wen[b] = ~(selected && we && wem[w*2+b/8]);
                    end
                    RAMSP4096X16 u_macro (
                        .Q(q_by_depth[d][w*16 +: 16]), .CLK(clk), .CEN(~selected),
                        .WEN(wen), .A(addr[11:0]), .D(din[w*16 +: 16]),
                        .EMA(3'd2), .EMAW(2'd0), .GWEN(~we), .RET1N(1'b1));
                end
            end
            assign dout = q_by_depth[addr_r[AW-1:12]];
        end else begin: unsupported_configuration
            assign dout = {DW{1'bx}};
        end
    endgenerate
endmodule


module shared_sram_512kbyte (
    input wire clk,
    input wire r0_en, output wire r0_ready, input wire [14:0] r0_addr,
    output wire [127:0] r0_rdata,
    input wire r1_en, output wire r1_ready, input wire [14:0] r1_addr,
    output wire [127:0] r1_rdata,
    input wire w0_en, output wire w0_ready, input wire [14:0] w0_addr,
    input wire [127:0] w0_wdata, input wire [15:0] w0_wstrb,
    input wire w1_en, output wire w1_ready, input wire [14:0] w1_addr,
    input wire [127:0] w1_wdata, input wire [15:0] w1_wstrb
);
    assign r0_ready = 1'b1;
    assign r1_ready = !r0_en || (r1_addr[1:0] != r0_addr[1:0]);
    assign w0_ready = 1'b1;
    assign w1_ready = !w0_en || (w1_addr[1:0] != w0_addr[1:0]);
    wire r0_fire = r0_en && r0_ready;
    wire r1_fire = r1_en && r1_ready;
    wire w0_fire = w0_en && w0_ready;
    wire w1_fire = w1_en && w1_ready;
    reg [1:0] r0_bank_r, r1_bank_r;
    reg [2:0] r0_depth_r, r1_depth_r;
    reg r0_read_pending, r1_read_pending;
    reg [127:0] r0_rdata_hold, r1_rdata_hold;
    always @(posedge clk) begin
        r0_read_pending <= r0_fire;
        r1_read_pending <= r1_fire;
        if (r0_fire) begin r0_bank_r <= r0_addr[1:0]; r0_depth_r <= r0_addr[14:12]; end
        if (r1_fire) begin r1_bank_r <= r1_addr[1:0]; r1_depth_r <= r1_addr[14:12]; end
    end
    wire [127:0] q [0:3][0:7];
    genvar bank, depth, width, bit_index;
    generate
        for (bank=0; bank<4; bank=bank+1) begin: banks
            for (depth=0; depth<8; depth=depth+1) begin: depths
                for (width=0; width<8; width=width+1) begin: widths
                    wire r0_select = r0_fire && r0_addr[1:0] == bank && r0_addr[14:12] == depth;
                    wire r1_select = r1_fire && r1_addr[1:0] == bank && r1_addr[14:12] == depth;
                    wire w0_select = w0_fire && w0_addr[1:0] == bank && w0_addr[14:12] == depth;
                    wire w1_select = w1_fire && w1_addr[1:0] == bank && w1_addr[14:12] == depth;
                    wire [9:0] read_addr = r0_select ? r0_addr[11:2] : r1_addr[11:2];
                    wire [9:0] write_addr = w0_select ? w0_addr[11:2] : w1_addr[11:2];
                    wire [127:0] write_data = w0_select ? w0_wdata : w1_wdata;
                    wire [15:0] write_strb = w0_select ? w0_wstrb : w1_wstrb;
                    wire [15:0] wenb;
                    for (bit_index=0; bit_index<16; bit_index=bit_index+1) begin: write_bits
                        assign wenb[bit_index] = ~((w0_select || w1_select) && write_strb[width*2 + bit_index/8]);
                    end
                    RAMTP1024X16 u_macro (
                        .QA(q[bank][depth][width*16 +: 16]), .CLKA(clk),
                        .CENA(~(r0_select || r1_select)), .AA(read_addr),
                        .CLKB(clk), .CENB(~(w0_select || w1_select)), .AB(write_addr),
                        .DB(write_data[width*16 +: 16]), .WENB(wenb),
                        .EMAA(3'd2), .EMAB(3'd2), .RET1N(1'b1), .COLLDISN(1'b1));
                end
            end
        end
    endgenerate
    // Capture after the macro outputs settle. Each channel then holds its last
    // accepted read even when the other channel subsequently reads the same macro.
    always @(negedge clk) begin
        if (r0_read_pending) r0_rdata_hold <= q[r0_bank_r][r0_depth_r];
        if (r1_read_pending) r1_rdata_hold <= q[r1_bank_r][r1_depth_r];
    end
    assign r0_rdata = r0_rdata_hold;
    assign r1_rdata = r1_rdata_hold;
endmodule
