// Shared LN64/FFN256 signed Q8.8 double-Block buffer.
// LN: 32 pairs = two Blocks per four-row group.
// FFN: 128 pairs = eight Blocks per four-row group.
module ln_gelu_q88_signed_block_buffer (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          ffn_mode,
    input  wire          in_valid,
    output wire          in_ready,
    input  wire [127:0]  in_values,
    input  wire [4:0]    in_row_group,
    input  wire [6:0]    in_pair_index,
    input  wire [3:0]    in_row_valid,
    input  wire          in_last,
    output wire          out_valid,
    input  wire          out_ready,
    output wire [2047:0] out_values,
    output wire [2047:0] out_packer_values,
    output wire [67:0]   out_maxima,
    output wire [4:0]    out_row_group,
    output wire [2:0]    out_block_index,
    output wire [3:0]    out_row_valid,
    output wire          out_last,
    output wire          busy,
    output reg           protocol_error
);
    reg [2047:0] data_mem [0:1];
    reg [67:0] max_mem [0:1];
    reg [4:0] group_mem [0:1];
    reg [2:0] block_mem [0:1];
    reg [3:0] row_valid_mem [0:1];
    reg last_mem [0:1];
    reg [1:0] entry_valid;
    reg write_select, read_select, packer_data_select;
    reg [67:0] running_max;
    reg [4:0] running_row_group;
    reg [3:0] running_row_valid;
    reg [6:0] expected_pair_index;

    wire block_first = in_pair_index[3:0] == 0;
    wire block_last = in_pair_index[3:0] == 15;
    wire out_pop = out_valid && out_ready;
    assign out_valid = entry_valid[read_select];
    assign in_ready = !entry_valid[write_select] || (out_pop && read_select == write_select);
    wire in_accept = in_valid && in_ready;

    function automatic [16:0] abs_q88(input [15:0] value);
        begin
            abs_q88 = value[15] ? ({1'b0, ~value} + 17'd1) : {1'b0, value};
        end
    endfunction

    reg [67:0] next_max;
    reg [16:0] even_magnitude, odd_magnitude;
    integer row;
    always @* begin
        next_max = block_first ? 68'd0 : running_max;
        even_magnitude = 17'd0;
        odd_magnitude = 17'd0;
        for (row = 0; row < 4; row = row + 1) begin
            even_magnitude = abs_q88(in_values[row*32 +: 16]);
            odd_magnitude = abs_q88(in_values[row*32+16 +: 16]);
            if (in_row_valid[row] && even_magnitude > next_max[row*17 +: 17])
                next_max[row*17 +: 17] = even_magnitude;
            if (in_row_valid[row] && odd_magnitude > next_max[row*17 +: 17])
                next_max[row*17 +: 17] = odd_magnitude;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            entry_valid <= 2'b00;
            write_select <= 1'b0;
            read_select <= 1'b0;
            packer_data_select <= 1'b0;
            running_max <= 68'd0;
            running_row_group <= 5'd0;
            running_row_valid <= 4'd0;
            expected_pair_index <= 7'd0;
            protocol_error <= 1'b0;
        end else begin
            if (out_pop) begin
                entry_valid[read_select] <= 1'b0;
                packer_data_select <= read_select;
                read_select <= ~read_select;
            end
            if (in_accept) begin
                if (in_pair_index != expected_pair_index ||
                    in_last != (in_pair_index == (ffn_mode ? 7'd127 : 7'd31))) begin
                    protocol_error <= 1'b1;
                end
                expected_pair_index <= in_last ? 7'd0 : in_pair_index + 1'b1;
                if (in_pair_index == 0) begin
                    running_row_group <= in_row_group;
                    running_row_valid <= in_row_valid;
                end else if (in_row_group != running_row_group ||
                             in_row_valid != running_row_valid) begin
                    protocol_error <= 1'b1;
                end
                data_mem[write_select][in_pair_index[3:0]*128 +: 128] <= in_values;
                running_max <= next_max;
                if (block_last) begin
                    entry_valid[write_select] <= 1'b1;
                    write_select <= ~write_select;
                    max_mem[write_select] <= next_max;
                    group_mem[write_select] <= running_row_group;
                    block_mem[write_select] <= ffn_mode ? in_pair_index[6:4] :
                                                         {2'b00, in_pair_index[4]};
                    row_valid_mem[write_select] <= running_row_valid;
                    last_mem[write_select] <= in_last;
                end
            end
        end
    end

    assign out_values = data_mem[read_select];
    assign out_packer_values = data_mem[packer_data_select];
    assign out_maxima = max_mem[read_select];
    assign out_row_group = group_mem[read_select];
    assign out_block_index = block_mem[read_select];
    assign out_row_valid = row_valid_mem[read_select];
    assign out_last = last_mem[read_select];
    assign busy = |entry_valid || expected_pair_index != 0;
endmodule
