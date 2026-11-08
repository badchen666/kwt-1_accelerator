// N7 comparison: four real LUT cores start all rows of a group together.
module ln_q88_rsqrt_scheduler_x4 (
    input wire clk,input wire rst_n,
    input wire stat_done_valid,input wire [1:0] stat_done_slot,
    input wire [87:0] stat_context_s,input wire [175:0] stat_context_v,
    input wire [3:0] stat_context_constant,input wire [11:0] stat_context_error,
    output reg group_r_done_valid,output reg [1:0] group_r_done_slot,
    input wire [1:0] norm_context_slot,output wire [87:0] norm_context_s,
    output wire [71:0] norm_context_r,output wire [3:0] norm_context_constant,
    output wire [11:0] norm_context_error,output reg protocol_error,output wire busy,
    output reg [31:0] request_count,output reg [31:0] queued_cycle_count
);
    reg signed [21:0] s_ctx[0:3][0:3];
    reg [17:0] r_ctx[0:3][0:3];
    reg [3:0] constant_ctx[0:3];
    reg [11:0] error_ctx[0:3];
    wire lut_start=stat_done_valid;
    wire [3:0] lut_done,lut_range_error;
    wire [71:0] lut_reciprocal;
    genvar row;
    generate for(row=0;row<4;row=row+1)begin:g_lut
        ln_q88_rsqrt_lut lut(
            .clk(clk),.rst_n(rst_n),.start(lut_start),
            .variance(stat_context_v[row*44+:44]),.constant_row(stat_context_constant[row]),
            .done(lut_done[row]),.reciprocal(lut_reciprocal[row*18+:18]),
            .range_error(lut_range_error[row]));
        assign norm_context_s[row*22+:22]=s_ctx[norm_context_slot][row];
        assign norm_context_r[row*18+:18]=r_ctx[norm_context_slot][row];
    end endgenerate
    assign norm_context_constant=constant_ctx[norm_context_slot];
    assign norm_context_error=error_ctx[norm_context_slot];
    reg tag_valid0,tag_valid1,tag_valid2;
    reg [1:0] tag_slot0,tag_slot1,tag_slot2;
    assign busy=tag_valid0||tag_valid1||tag_valid2||(|lut_done)||group_r_done_valid;
    integer row_index;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            group_r_done_valid<=0;group_r_done_slot<=0;protocol_error<=0;
            request_count<=0;queued_cycle_count<=0;
            tag_valid0<=0;tag_valid1<=0;tag_valid2<=0;
            tag_slot0<=0;tag_slot1<=0;tag_slot2<=0;
            for(row_index=0;row_index<4;row_index=row_index+1)begin
                s_ctx[0][row_index]<=0;s_ctx[1][row_index]<=0;
                s_ctx[2][row_index]<=0;s_ctx[3][row_index]<=0;
                r_ctx[0][row_index]<=0;r_ctx[1][row_index]<=0;
                r_ctx[2][row_index]<=0;r_ctx[3][row_index]<=0;
            end
            constant_ctx[0]<=0;constant_ctx[1]<=0;constant_ctx[2]<=0;constant_ctx[3]<=0;
            error_ctx[0]<=0;error_ctx[1]<=0;error_ctx[2]<=0;error_ctx[3]<=0;
        end else begin
            group_r_done_valid<=0;
            tag_valid0<=lut_start;tag_slot0<=stat_done_slot;
            tag_valid1<=tag_valid0;tag_slot1<=tag_slot0;
            tag_valid2<=tag_valid1;tag_slot2<=tag_slot1;
            if(lut_start)begin
                if(tag_valid0||tag_valid1||tag_valid2)protocol_error<=1;
                request_count<=request_count+4;
                constant_ctx[stat_done_slot]<=stat_context_constant;
                error_ctx[stat_done_slot]<=stat_context_error;
                for(row_index=0;row_index<4;row_index=row_index+1)
                    s_ctx[stat_done_slot][row_index]<=stat_context_s[row_index*22+:22];
            end
            if(|lut_done)begin
                if(!tag_valid2||(lut_done!=4'b1111))protocol_error<=1;
                else begin
                    for(row_index=0;row_index<4;row_index=row_index+1)begin
                        r_ctx[tag_slot2][row_index]<=lut_reciprocal[row_index*18+:18];
                        if(lut_range_error[row_index])
                            error_ctx[tag_slot2][row_index*3+:3]<=3'd5;
                    end
                    group_r_done_valid<=1;group_r_done_slot<=tag_slot2;
                end
            end
        end
    end
endmodule
