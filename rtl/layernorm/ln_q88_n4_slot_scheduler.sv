// N4 four-slot scheduler.  A slot remains owned until its final raw Entry
// has been accepted by the normalization pipeline, not merely read from RAM.
module ln_q88_n4_slot_scheduler (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         ln_mode,
    input  wire         dual_slot_mode,

    input  wire         group_valid,
    output wire         group_ready,
    input  wire [4:0]   group_row_group,
    input  wire [3:0]   group_row_valid,
    input  wire [1:0]   group_slot,

    input  wire         x_valid,
    output wire         x_ready,
    input  wire [127:0] x_data,

    output wire         stat_req_valid,
    input  wire         stat_req_ready,
    output wire [4:0]   stat_req_row_group,
    output wire [3:0]   stat_req_row_valid,
    output wire [1:0]   stat_req_slot,
    input  wire         stat_done_valid,
    input  wire [1:0]   stat_done_slot,

    output wire         ln_wr_valid,
    input  wire         ln_wr_ready,
    output wire [6:0]   ln_wr_addr,
    output wire [127:0] ln_wr_data,
    output wire         ln_rd_valid,
    input  wire         ln_rd_ready,
    output wire [6:0]   ln_rd_addr,
    input  wire         ln_rd_data_valid,
    input  wire [127:0] ln_rd_data,

    output wire         y_valid,
    input  wire         y_ready,
    output wire [127:0] y_data,
    output wire [4:0]   y_row_group,
    output wire [3:0]   y_row_valid,
    output wire [4:0]   y_pair_index,
    output wire         y_last,
    output wire [1:0]   y_slot,
    output reg          protocol_error,
    output wire         busy
);
    localparam [2:0] SLOT_FREE    = 3'd0;
    localparam [2:0] SLOT_FILLING = 3'd1;
    localparam [2:0] SLOT_WAIT    = 3'd2;
    localparam [2:0] SLOT_READY   = 3'd3;
    localparam [2:0] SLOT_DRAIN   = 3'd4;

    reg [2:0] slot_state [0:3];
    reg [4:0] slot_row_group [0:3];
    reg [3:0] slot_row_valid [0:3];

    reg       fill_active;
    reg [4:0] fill_row_group;
    reg [3:0] fill_row_valid;
    reg [1:0] fill_slot;
    reg [4:0] fill_pair;

    reg       stat_pending;
    reg [4:0] pending_row_group;
    reg [3:0] pending_row_valid;
    reg [1:0] pending_slot;

    reg [1:0] read_slot;
    reg [4:0] read_pair;

    reg       rd_meta_valid;
    reg [4:0] rd_meta_row_group;
    reg [3:0] rd_meta_row_valid;
    reg [4:0] rd_meta_pair;
    reg       rd_meta_last;
    reg [1:0] rd_meta_slot;

    reg [127:0] out_data [0:3];
    reg [4:0]   out_row_group [0:3];
    reg [3:0]   out_row_valid [0:3];
    reg [4:0]   out_pair [0:3];
    reg         out_last [0:3];
    reg [1:0]   out_slot [0:3];
    reg [1:0]   out_wr_ptr;
    reg [1:0]   out_rd_ptr;
    reg [2:0]   out_count;

    wire [1:0] expected_slot = dual_slot_mode ? {1'b0, group_row_group[0]}
                                               : group_row_group[1:0];
    wire slot_number_ok = dual_slot_mode ? !group_slot[1] : 1'b1;

    assign ln_wr_valid = ln_mode && fill_active && x_valid;
    assign ln_wr_addr  = {fill_slot, fill_pair};
    assign ln_wr_data  = x_data;
    assign x_ready     = ln_mode && fill_active && ln_wr_ready;
    wire x_accept      = x_valid && x_ready;
    wire last_x        = x_accept && (fill_pair == 5'd31);

    assign stat_req_valid     = stat_pending || last_x;
    assign stat_req_row_group = stat_pending ? pending_row_group : fill_row_group;
    assign stat_req_row_valid = stat_pending ? pending_row_valid : fill_row_valid;
    assign stat_req_slot      = stat_pending ? pending_slot : fill_slot;

    wire output_credit = ({1'b0, out_count} + {3'd0, rd_meta_valid}) < 4;
    wire read_candidate = ln_mode && (slot_state[read_slot] == SLOT_READY);
    assign ln_rd_valid = read_candidate && output_credit && ln_rd_ready;
    assign ln_rd_addr  = {read_slot, read_pair};
    wire last_read = ln_rd_valid && (read_pair == 5'd31);

    wire out_push = ln_rd_data_valid && rd_meta_valid;
    wire out_pop  = y_valid && y_ready;
    wire slot_output_done = out_pop && out_last[out_rd_ptr];
    wire slot_free_now = (slot_state[group_slot] == SLOT_FREE) ||
                         (slot_output_done && (out_slot[out_rd_ptr] == group_slot) &&
                          (slot_state[group_slot] == SLOT_DRAIN));
    assign group_ready = ln_mode && !stat_pending &&
                         (!fill_active || (last_x && stat_req_ready)) &&
                         (group_slot == expected_slot) && slot_number_ok &&
                         slot_free_now;
    wire group_accept = group_valid && group_ready;

    assign y_valid     = out_count != 0;
    assign y_data      = out_data[out_rd_ptr];
    assign y_row_group = out_row_group[out_rd_ptr];
    assign y_row_valid = out_row_valid[out_rd_ptr];
    assign y_pair_index= out_pair[out_rd_ptr];
    assign y_last      = out_last[out_rd_ptr];
    assign y_slot      = out_slot[out_rd_ptr];

    assign busy = fill_active || stat_pending || rd_meta_valid || (out_count != 0) ||
                  (slot_state[0] != SLOT_FREE) || (slot_state[1] != SLOT_FREE) ||
                  (slot_state[2] != SLOT_FREE) || (slot_state[3] != SLOT_FREE);

    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < 4; i = i + 1) begin
                slot_state[i] <= SLOT_FREE;
                slot_row_group[i] <= 0;
                slot_row_valid[i] <= 0;
            end
            fill_active <= 0;
            fill_row_group <= 0;
            fill_row_valid <= 0;
            fill_slot <= 0;
            fill_pair <= 0;
            stat_pending <= 0;
            pending_row_group <= 0;
            pending_row_valid <= 0;
            pending_slot <= 0;
            read_slot <= 0;
            read_pair <= 0;
            rd_meta_valid <= 0;
            rd_meta_row_group <= 0;
            rd_meta_row_valid <= 0;
            rd_meta_pair <= 0;
            rd_meta_last <= 0;
            rd_meta_slot <= 0;
            out_wr_ptr <= 0;
            out_rd_ptr <= 0;
            out_count <= 0;
            protocol_error <= 0;
        end else begin
            rd_meta_valid <= ln_rd_valid;
            if (ln_rd_valid) begin
                rd_meta_row_group <= slot_row_group[read_slot];
                rd_meta_row_valid <= slot_row_valid[read_slot];
                rd_meta_pair <= read_pair;
                rd_meta_last <= read_pair == 5'd31;
                rd_meta_slot <= read_slot;
            end

            if (ln_rd_valid) begin
                if (read_pair == 5'd31) begin
                    // All addresses are issued, but ownership is retained in
                    // DRAIN until the final queued Entry enters normalization.
                    slot_state[read_slot] <= SLOT_DRAIN;
                    read_pair <= 0;
                    if (dual_slot_mode)
                        read_slot <= (read_slot == 0) ? 2'd1 : 2'd0;
                    else if (read_slot == 2'd3)
                        read_slot <= 0;
                    else
                        read_slot <= read_slot + 1'b1;
                end else begin
                    read_pair <= read_pair + 1'b1;
                end
            end

            if (stat_pending && stat_req_ready)
                stat_pending <= 0;
            if (x_accept) begin
                if (fill_pair == 5'd31) begin
                    slot_state[fill_slot] <= SLOT_WAIT;
                    if (!stat_req_ready) begin
                        stat_pending <= 1;
                        pending_row_group <= fill_row_group;
                        pending_row_valid <= fill_row_valid;
                        pending_slot <= fill_slot;
                    end
                end else begin
                    fill_pair <= fill_pair + 1'b1;
                end
            end
            if (last_x)
                fill_active <= 0;

            if (stat_done_valid) begin
                if (slot_state[stat_done_slot] != SLOT_WAIT) begin
                    protocol_error <= 1;
                end else begin
                    slot_state[stat_done_slot] <= SLOT_READY;
                end
            end

            if (slot_output_done) begin
                if (slot_state[out_slot[out_rd_ptr]] != SLOT_DRAIN)
                    protocol_error <= 1;
                else
                    slot_state[out_slot[out_rd_ptr]] <= SLOT_FREE;
            end

            // This assignment is deliberately last: a release and a new group
            // allocation on the same edge must resolve to FILLING.
            if (group_accept) begin
                fill_active <= 1;
                fill_row_group <= group_row_group;
                fill_row_valid <= group_row_valid;
                fill_slot <= group_slot;
                fill_pair <= 0;
                slot_state[group_slot] <= SLOT_FILLING;
                slot_row_group[group_slot] <= group_row_group;
                slot_row_valid[group_slot] <= group_row_valid;
            end
            if (group_valid && (group_slot != expected_slot || !slot_number_ok))
                protocol_error <= 1;

            if (ln_rd_data_valid && !rd_meta_valid)
                protocol_error <= 1;
            if (out_push && out_count == 4 && !out_pop)
                protocol_error <= 1;

            if (out_push) begin
                out_data[out_wr_ptr] <= ln_rd_data;
                out_row_group[out_wr_ptr] <= rd_meta_row_group;
                out_row_valid[out_wr_ptr] <= rd_meta_row_valid;
                out_pair[out_wr_ptr] <= rd_meta_pair;
                out_last[out_wr_ptr] <= rd_meta_last;
                out_slot[out_wr_ptr] <= rd_meta_slot;
                out_wr_ptr <= out_wr_ptr + 1'b1;
            end
            if (out_pop)
                out_rd_ptr <= out_rd_ptr + 1'b1;
            case ({out_push, out_pop})
                2'b10: out_count <= out_count + 1'b1;
                2'b01: out_count <= out_count - 1'b1;
                default: out_count <= out_count;
            endcase
        end
    end
endmodule
