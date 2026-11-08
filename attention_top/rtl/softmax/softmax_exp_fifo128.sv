// 128-entry FIFO: per-address release with two 128x64 data banks.
module softmax_exp_fifo128 (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         in_valid,
    output wire         in_ready,
    input  wire [127:0] in_data,
    input  wire [7:0]   in_valid_mask,
    input  wire [4:0]   in_row_group,
    input  wire [5:0]   in_pair_index,
    input  wire         in_last,
    output wire         out_valid,
    input  wire         out_ready,
    output wire [127:0] out_data,
    output wire [7:0]   out_valid_mask,
    output wire [4:0]   out_row_group,
    output wire [5:0]   out_pair_index,
    output wire         out_last,
    output wire [8:0]   occupancy,
    output reg          overflow,
    output reg          underflow,
    output reg          protocol_error
);
    localparam integer DEPTH = 128;
    localparam integer ADDR_W = 7;
    localparam integer READ_W = 148;
    reg [ADDR_W-1:0] wr_ptr, rd_ptr;
    reg [8:0] count;
    reg [19:0] meta_mem [0:DEPTH-1];
    reg [19:0] meta_rd;
    wire [63:0] in_even = {in_data[111:96], in_data[79:64], in_data[47:32], in_data[15:0]};
    wire [63:0] in_odd = {in_data[127:112], in_data[95:80], in_data[63:48], in_data[31:16]};
    wire [19:0] in_meta = {in_row_group, in_pair_index, in_last, in_valid_mask};
    wire mem_write = in_valid && in_ready;
    wire fifo_read;
    reg [READ_W-1:0] out_q0, out_q1;
    reg [1:0] out_count;
    reg rd_pending;
    wire out_pop = (out_count != 0) && out_ready;
    // Logical queue occupancy includes entries already prefetched out of the
    // data RAM but not yet consumed by normalization. The two output entries
    // are storage, not two extra credits beyond the evaluated 128-entry depth.
    // A same-cycle output pop frees one credit for a same-cycle input write.
    assign in_ready = (occupancy < 9'd128) || out_pop;
    assign occupancy = count + {7'd0, out_count} + {8'd0, rd_pending};

`ifdef SOFTMAX_USE_SMIC40_SRAM
    wire [63:0] even_rd, odd_rd;
    softmax_sram_1r1w #(.WIDTH(64), .DEPTH(DEPTH), .ADDR_W(ADDR_W)) u_even_ram (
        .clk(clk), .read_en(fifo_read), .read_address(rd_ptr), .read_data(even_rd),
        .write_en(mem_write), .write_address(wr_ptr), .write_data(in_even)
    );
    softmax_sram_1r1w #(.WIDTH(64), .DEPTH(DEPTH), .ADDR_W(ADDR_W)) u_odd_ram (
        .clk(clk), .read_en(fifo_read), .read_address(rd_ptr), .read_data(odd_rd),
        .write_en(mem_write), .write_address(wr_ptr), .write_data(in_odd)
    );
    always @(posedge clk) begin
        if (mem_write) meta_mem[wr_ptr] <= in_meta;
        if (fifo_read) meta_rd <= meta_mem[rd_ptr];
    end
`else
    reg [63:0] even_mem [0:DEPTH-1];
    reg [63:0] odd_mem [0:DEPTH-1];
    reg [63:0] even_rd, odd_rd;
    always @(posedge clk) begin
        if (mem_write) begin
            even_mem[wr_ptr] <= in_even;
            odd_mem[wr_ptr] <= in_odd;
            meta_mem[wr_ptr] <= in_meta;
        end
        if (fifo_read) begin
            even_rd <= even_mem[rd_ptr];
            odd_rd <= odd_mem[rd_ptr];
            meta_rd <= meta_mem[rd_ptr];
        end
    end
`endif
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_ptr <= {ADDR_W{1'b0}};
            rd_ptr <= {ADDR_W{1'b0}};
        end else begin
            if (mem_write)
                wr_ptr <= (wr_ptr == 7'd127) ? {ADDR_W{1'b0}} : wr_ptr + 1'b1;
            if (fifo_read)
                rd_ptr <= (rd_ptr == 7'd127) ? {ADDR_W{1'b0}} : rd_ptr + 1'b1;
        end
    end

    wire out_push = rd_pending;
    reg [2:0] prefetch_space;
    always @* prefetch_space = 3'd2 - {1'b0, out_count} - {2'b0, rd_pending} + out_pop;
    assign fifo_read = (count != 0) && (prefetch_space != 0);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_pending <= 1'b0;
            out_q0 <= {READ_W{1'b0}};
            out_q1 <= {READ_W{1'b0}};
            out_count <= 2'd0;
        end else begin
            rd_pending <= fifo_read;
            case ({out_push, out_pop})
                2'b10: begin
                    if (out_count == 0) out_q0 <= {meta_rd, odd_rd, even_rd};
                    else out_q1 <= {meta_rd, odd_rd, even_rd};
                    out_count <= out_count + 1'b1;
                end
                2'b01: begin
                    if (out_count == 2) out_q0 <= out_q1;
                    out_count <= out_count - 1'b1;
                end
                2'b11: begin
                    if (out_count == 1) out_q0 <= {meta_rd, odd_rd, even_rd};
                    else begin
                        out_q0 <= out_q1;
                        out_q1 <= {meta_rd, odd_rd, even_rd};
                    end
                end
                default: begin end
            endcase
        end
    end
    wire [19:0] out_meta;
    wire [63:0] out_odd, out_even;
    assign {out_meta, out_odd, out_even} = out_q0;
    assign out_valid = out_count != 0;
    assign out_data = {
        out_odd[63:48], out_even[63:48], out_odd[47:32], out_even[47:32],
        out_odd[31:16], out_even[31:16], out_odd[15:0], out_even[15:0]
    };
    assign {out_row_group, out_pair_index, out_last, out_valid_mask} = out_meta;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            count <= 9'd0;
            overflow <= 1'b0;
            underflow <= 1'b0;
            protocol_error <= 1'b0;
        end else begin
            case ({mem_write, fifo_read})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
            if (mem_write && count >= 9'd128) overflow <= 1'b1;
            if (fifo_read && count == 0) underflow <= 1'b1;
            if (mem_write && fifo_read && wr_ptr == rd_ptr) protocol_error <= 1'b1;
        end
    end
endmodule
