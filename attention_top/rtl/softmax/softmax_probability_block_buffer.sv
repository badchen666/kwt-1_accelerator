// Two probability blocks: 2 x 2 rows x 32 columns x 16 bits.
module softmax_probability_block_buffer (
    input wire clk, input wire rst_n, input wire in_valid, output wire in_ready,
    input wire [63:0] in_probabilities, input wire [3:0] in_valid_mask,
    input wire [5:0] in_row_group, input wire [5:0] in_pair_index, input wire in_last,
    output wire out_valid, input wire out_ready,
    output wire [1023:0] out_probabilities, output wire [1023:0] out_packer_probabilities,
    output wire [31:0] out_maxima, output wire [5:0] out_row_group,
    output wire [1:0] out_block_index, output wire [1:0] out_row_valid,
    output wire out_last, output reg protocol_error
);
    reg [1023:0] data_mem [0:1];
    reg [31:0] max_mem [0:1];
    reg [5:0] group_mem [0:1];
    reg [1:0] block_mem [0:1],row_valid_mem [0:1];
    reg last_mem [0:1];
    reg [1:0] entry_valid;
    reg write_select,read_select,packer_data_select;
    reg [31:0] running_max,next_max;
    reg [1:0] running_row_valid;
    reg [5:0] expected_pair_index;
    wire block_last = in_pair_index == 15 || in_pair_index == 31 ||
        in_pair_index == 47 || in_pair_index == 49;
    wire [1:0] block_index = in_pair_index == 49 ? 3 : in_pair_index[5:4];
    wire block_first = in_pair_index[3:0] == 0;
    wire out_pop = out_valid && out_ready;
    assign out_valid = entry_valid[read_select];
    assign in_ready = !entry_valid[write_select] || (out_pop && read_select == write_select);
    wire in_accept = in_valid && in_ready;
    integer row;
    always @* begin
        next_max = block_first ? 0 : running_max;
        for (row = 0; row < 2; row = row + 1) begin
            if (in_valid_mask[row*2] &&
                in_probabilities[row*32 +: 16] > next_max[row*16 +: 16])
                next_max[row*16 +: 16] = in_probabilities[row*32 +: 16];
            if (in_valid_mask[row*2+1] &&
                in_probabilities[row*32+16 +: 16] > next_max[row*16 +: 16])
                next_max[row*16 +: 16] = in_probabilities[row*32+16 +: 16];
        end
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            entry_valid <= 0; write_select <= 0; read_select <= 0; packer_data_select <= 0;
            running_max <= 0; running_row_valid <= 0; expected_pair_index <= 0; protocol_error <= 0;
        end else begin
            if (out_pop) begin
                entry_valid[read_select] <= 0; packer_data_select <= read_select;
                read_select <= ~read_select;
            end
            if (in_accept) begin
                if (in_pair_index != expected_pair_index) protocol_error <= 1;
                expected_pair_index <= in_last ? 0 : in_pair_index + 1'b1;
                if (in_pair_index == 48) data_mem[write_select] <= 0;
                data_mem[write_select][in_pair_index[3:0]*64 +: 64] <= in_probabilities;
                running_max <= next_max;
                if (block_first) running_row_valid <= {in_valid_mask[2],in_valid_mask[0]};
                if (block_last) begin
                    entry_valid[write_select] <= 1; write_select <= ~write_select;
                    max_mem[write_select] <= next_max; group_mem[write_select] <= in_row_group;
                    block_mem[write_select] <= block_index;
                    row_valid_mem[write_select] <= block_first ?
                        {in_valid_mask[2],in_valid_mask[0]} : running_row_valid;
                    last_mem[write_select] <= in_last;
                end
            end
        end
    end
    assign out_probabilities = data_mem[read_select];
    assign out_packer_probabilities = data_mem[packer_data_select];
    assign out_maxima = max_mem[read_select];
    assign out_row_group = group_mem[read_select];
    assign out_block_index = block_mem[read_select];
    assign out_row_valid = row_valid_mem[read_select];
    assign out_last = last_mem[read_select];
endmodule
