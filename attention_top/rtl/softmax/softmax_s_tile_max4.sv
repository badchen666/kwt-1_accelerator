// Compute two SQ8.8 row maxima for each independent two-row group.
module softmax_s_tile_max4 (
    input wire clk, input wire rst_n, input wire group_cmd_valid,
    input wire group_cmd_ready, input wire [5:0] group_cmd_row_group,
    input wire tile_valid, input wire [63:0] tile_data,
    input wire [5:0] tile_row_group, input wire [5:0] tile_col_tile,
    input wire [3:0] tile_row_valid, input wire [3:0] tile_col_valid,
    input wire [5:0] read_row_group, output wire [31:0] read_max_values,
    output wire read_max_valid, output reg protocol_error
);
    localparam [31:0] MIN_FX16_X2 = {2{16'h8000}};
    reg [31:0] running_max,next_max;
    reg [31:0] max_mem [0:49];
    reg [49:0] max_valid;
    integer row,col;
    always @* begin
        next_max = tile_col_tile == 0 ? MIN_FX16_X2 : running_max;
        for (row = 0; row < 2; row = row + 1)
            for (col = 0; col < 2; col = col + 1)
                if (tile_row_valid[row] && tile_col_valid[col] &&
                    $signed(tile_data[(row*2+col)*16 +: 16]) >
                    $signed(next_max[row*16 +: 16]))
                    next_max[row*16 +: 16] = tile_data[(row*2+col)*16 +: 16];
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin running_max <= MIN_FX16_X2; max_valid <= 0; protocol_error <= 0; end
        else begin
            if (group_cmd_valid && group_cmd_ready) max_valid[group_cmd_row_group] <= 0;
            if (tile_valid) begin
                if (tile_row_group > 49 || tile_col_tile > 49) protocol_error <= 1;
                else begin
                    running_max <= next_max;
                    if (tile_col_tile == 49) begin
                        max_mem[tile_row_group] <= next_max;
                        max_valid[tile_row_group] <= 1;
                        running_max <= MIN_FX16_X2;
                    end
                end
            end
        end
    end
    assign read_max_values = max_mem[read_row_group];
    assign read_max_valid = max_valid[read_row_group];
endmodule
