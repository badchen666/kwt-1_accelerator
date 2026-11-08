// Two probability blocks: 2 x 4 rows x 32 columns x 16 bits.
// The write side accepts 4x2 probabilities per cycle; the read side presents
// a complete registered block and its four unsigned maxima to S3.
module softmax_probability_block_buffer (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          in_valid,
    output wire          in_ready,
    input  wire [127:0]  in_probabilities,
    input  wire [7:0]    in_valid_mask,
    input  wire [4:0]    in_row_group,
    input  wire [5:0]    in_pair_index,
    input  wire          in_last,
    output wire          out_valid,
    input  wire          out_ready,
    output wire [2047:0] out_probabilities,
    output wire [2047:0] out_packer_probabilities,
    output wire [63:0]   out_maxima,
    output wire [4:0]    out_row_group,
    output wire [1:0]    out_block_index,
    output wire [3:0]    out_row_valid,
    output wire          out_last,
    output reg           protocol_error
);
    reg [2047:0] data_mem [0:1];
    reg [63:0] max_mem [0:1];
    reg [4:0] group_mem [0:1];
    reg [1:0] block_mem [0:1];
    reg [3:0] row_valid_mem [0:1];
    reg last_mem [0:1];
    reg [1:0] entry_valid;
    reg write_select, read_select;
    reg packer_data_select;
    reg [63:0] running_max;
    reg [3:0] running_row_valid;
    reg [5:0] expected_pair_index;

    wire block_last = (in_pair_index == 6'd15) || (in_pair_index == 6'd31) ||
                      (in_pair_index == 6'd47) || (in_pair_index == 6'd49);
    wire [1:0] block_index = (in_pair_index == 6'd49) ? 2'd3 : in_pair_index[5:4];
    wire block_first = in_pair_index[3:0] == 0;
    wire out_pop = out_valid && out_ready;
    assign out_valid = entry_valid[read_select];
    assign in_ready = !entry_valid[write_select] || (out_pop && read_select == write_select);
    wire in_accept = in_valid && in_ready;

    reg [63:0] next_max;
    integer row;
    always @* begin
        next_max = block_first ? 64'd0 : running_max;
        for (row = 0; row < 4; row = row + 1) begin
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
            entry_valid <= 2'b00;
            write_select <= 1'b0;
            read_select <= 1'b0;
            packer_data_select <= 1'b0;
            running_max <= 64'd0;
            running_row_valid <= 4'd0;
            expected_pair_index <= 6'd0;
            protocol_error <= 1'b0;
        end else begin
            if (out_pop) begin
                entry_valid[read_select] <= 1'b0;
                packer_data_select <= read_select;
                read_select <= ~read_select;
            end
            if (in_accept) begin
                if (in_pair_index != expected_pair_index)
                    protocol_error <= 1'b1;
                expected_pair_index <= in_last ? 6'd0 : in_pair_index + 1'b1;
                if (in_pair_index == 6'd48)
                    data_mem[write_select] <= 2048'd0;
                data_mem[write_select][in_pair_index[3:0]*128 +: 128] <= in_probabilities;
                running_max <= next_max;
                if (block_first)
                    running_row_valid <= {in_valid_mask[6], in_valid_mask[4],
                                          in_valid_mask[2], in_valid_mask[0]};
                if (block_last) begin
                    entry_valid[write_select] <= 1'b1;
                    write_select <= ~write_select;
                    max_mem[write_select] <= next_max;
                    group_mem[write_select] <= in_row_group;
                    block_mem[write_select] <= block_index;
                    row_valid_mem[write_select] <= block_first ?
                        {in_valid_mask[6], in_valid_mask[4], in_valid_mask[2], in_valid_mask[0]} :
                        running_row_valid;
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
