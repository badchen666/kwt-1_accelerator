// Compute four SQ8.8 row maxima as FX16 tiles arrive, then retain one result
// per row group.  The S Vector FIFO is read by exp only after this result is
// available; a single S stream therefore never needs a second replay pass.
module softmax_s_tile_max4 (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         group_cmd_valid,
    input  wire         group_cmd_ready,
    input  wire [4:0]   group_cmd_row_group,
    input  wire         tile_valid,
    input  wire [255:0] tile_data,
    input  wire [4:0]   tile_row_group,
    input  wire [4:0]   tile_col_tile,
    input  wire [3:0]   tile_row_valid,
    input  wire [3:0]   tile_col_valid,
    input  wire [4:0]   read_row_group,
    output wire [63:0]  read_max_values,
    output wire         read_max_valid,
    output reg          protocol_error
);
    localparam [63:0] MIN_FX16_X4 = {4{16'h8000}};
    reg [63:0] running_max;
    reg [63:0] next_max;
    reg [63:0] max_mem [0:24];
    reg [24:0] max_valid;
    integer row;
    integer col;

    always @* begin
        next_max = (tile_col_tile == 0) ? MIN_FX16_X4 : running_max;
        for (row = 0; row < 4; row = row + 1) begin
            for (col = 0; col < 4; col = col + 1) begin
                if (tile_row_valid[row] && tile_col_valid[col] &&
                    ($signed(tile_data[(row*4+col)*16 +: 16]) >
                     $signed(next_max[row*16 +: 16])))
                    next_max[row*16 +: 16] = tile_data[(row*4+col)*16 +: 16];
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            running_max <= MIN_FX16_X4;
            max_valid <= 25'd0;
            protocol_error <= 1'b0;
        end else begin
            if (group_cmd_valid && group_cmd_ready)
                max_valid[group_cmd_row_group] <= 1'b0;
            if (tile_valid) begin
                if (tile_row_group > 5'd24 || tile_col_tile > 5'd24)
                    protocol_error <= 1'b1;
                else begin
                    running_max <= next_max;
                    if (tile_col_tile == 5'd24) begin
                        max_mem[tile_row_group] <= next_max;
                        max_valid[tile_row_group] <= 1'b1;
                        running_max <= MIN_FX16_X4;
                    end
                end
            end
        end
    end

    assign read_max_values = max_mem[read_row_group];
    assign read_max_valid = max_valid[read_row_group];
endmodule
