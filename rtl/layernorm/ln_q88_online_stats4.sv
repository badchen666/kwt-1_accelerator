// N7 folded statistics: four square lanes and two variance lanes.
// Each 128-bit entry is accepted every two cycles; rows 0/1 use the first
// cycle and rows 2/3 the second. Arithmetic and rounding are unchanged.
module ln_q88_online_stats4 (
    input wire clk,input wire rst_n,
    input wire x_valid,output wire x_ready,input wire [6:0] x_addr,input wire [127:0] x_data,
    input wire stat_req_valid,output wire stat_req_ready,input wire [1:0] stat_req_slot,
    output reg stat_done_valid,output reg [1:0] stat_done_slot,
    input wire [1:0] stat_context_slot,output reg [87:0] stat_context_s,
    output reg [147:0] stat_context_q,output reg [171:0] stat_context_d,
    output reg [175:0] stat_context_v,output reg [3:0] stat_context_constant,
    output reg [11:0] stat_context_error,output reg protocol_error,output wire busy
);
    localparam [2:0] ERR_OK=3'd0,ERR_INTERNAL=3'd6;
    reg signed [21:0] sum_acc[0:3][0:3];
    reg [36:0] square_acc[0:3][0:3];
    reg signed [21:0] sum_ctx[0:3][0:3];
    reg [36:0] square_ctx[0:3][0:3];
    reg [42:0] d_ctx[0:3][0:3];
    reg [43:0] v_ctx[0:3][0:3];
    reg [3:0] constant_ctx[0:3];
    reg [11:0] error_ctx[0:3];
    reg [4:0] expected_pair[0:3];
    reg pending_valid;
    reg [6:0] pending_addr;
    reg [127:0] pending_data;

    wire [127:0] calc_data=pending_valid?pending_data:x_data;
    wire [6:0] calc_addr=pending_valid?pending_addr:x_addr;
    reg signed [15:0] lane_value[0:3];
    reg signed [31:0] lane_square[0:3];
    reg signed [21:0] pair_sum[0:1];
    reg [36:0] pair_square[0:1];
    reg signed [21:0] final_s[0:1];
    reg [36:0] final_q[0:1];
    reg signed [43:0] final_s_square[0:1];
    reg [42:0] shifted_q[0:1];
    reg signed [44:0] variance_middle[0:1];
    reg [42:0] final_d[0:1];
    reg [43:0] final_v[0:1];
    reg [1:0] final_constant;
    reg [5:0] final_error;
    integer comb_row,row_number,data_offset;
    always @* begin
        final_constant=0;final_error=0;
        for(comb_row=0;comb_row<2;comb_row=comb_row+1)begin
            row_number=(pending_valid?2:0)+comb_row;
            data_offset=(pending_valid?64:0)+comb_row*32;
            lane_value[comb_row*2]=$signed(calc_data[data_offset+:16]);
            lane_value[comb_row*2+1]=$signed(calc_data[data_offset+16+:16]);
            lane_square[comb_row*2]=lane_value[comb_row*2]*lane_value[comb_row*2];
            lane_square[comb_row*2+1]=lane_value[comb_row*2+1]*lane_value[comb_row*2+1];
            pair_sum[comb_row]={{6{calc_data[data_offset+15]}},calc_data[data_offset+:16]}+
                {{6{calc_data[data_offset+31]}},calc_data[data_offset+16+:16]};
            pair_square[comb_row]={5'd0,lane_square[comb_row*2][31:0]}+
                {5'd0,lane_square[comb_row*2+1][31:0]};
            if(calc_addr[4:0]==0)begin
                final_s[comb_row]=pair_sum[comb_row];final_q[comb_row]=pair_square[comb_row];
            end else begin
                final_s[comb_row]=sum_acc[calc_addr[6:5]][row_number]+pair_sum[comb_row];
                final_q[comb_row]=square_acc[calc_addr[6:5]][row_number]+pair_square[comb_row];
            end
            final_s_square[comb_row]=final_s[comb_row]*final_s[comb_row];
            shifted_q[comb_row]={final_q[comb_row],6'd0};
            variance_middle[comb_row]=$signed({2'b00,shifted_q[comb_row]})-
                $signed({1'b0,final_s_square[comb_row]});
            if(variance_middle[comb_row][44]||variance_middle[comb_row][43])begin
                final_d[comb_row]=0;final_v[comb_row]=0;
                final_constant[comb_row]=0;final_error[comb_row*3+:3]=ERR_INTERNAL;
            end else begin
                final_d[comb_row]=variance_middle[comb_row][42:0];
                final_v[comb_row]={1'b0,variance_middle[comb_row][42:0]}+44'd268;
                final_constant[comb_row]=(variance_middle[comb_row]==0);
                final_error[comb_row*3+:3]=ERR_OK;
            end
        end
    end
    integer context_row;
    always @* begin
        for(context_row=0;context_row<4;context_row=context_row+1)begin
            stat_context_s[context_row*22+:22]=sum_ctx[stat_context_slot][context_row];
            stat_context_q[context_row*37+:37]=square_ctx[stat_context_slot][context_row];
            stat_context_d[context_row*43+:43]=d_ctx[stat_context_slot][context_row];
            stat_context_v[context_row*44+:44]=v_ctx[stat_context_slot][context_row];
        end
        stat_context_constant=constant_ctx[stat_context_slot];
        stat_context_error=error_ctx[stat_context_slot];
    end
    assign x_ready=!pending_valid;
    wire x_accept=x_valid&&x_ready;
    assign stat_req_ready=pending_valid&&(pending_addr[4:0]==31);
    wire request_ok=stat_req_valid&&stat_req_ready&&(stat_req_slot==pending_addr[6:5]);
    assign busy=pending_valid||stat_done_valid||
        (expected_pair[0]!=0)||(expected_pair[1]!=0)||(expected_pair[2]!=0)||(expected_pair[3]!=0);
    integer seq_slot,seq_row,physical_row;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            pending_valid<=0;pending_addr<=0;pending_data<=0;stat_done_valid<=0;stat_done_slot<=0;
            protocol_error<=0;
            for(seq_slot=0;seq_slot<4;seq_slot=seq_slot+1)begin
                expected_pair[seq_slot]<=0;constant_ctx[seq_slot]<=0;error_ctx[seq_slot]<=0;
                for(seq_row=0;seq_row<4;seq_row=seq_row+1)begin
                    sum_acc[seq_slot][seq_row]<=0;square_acc[seq_slot][seq_row]<=0;
                    sum_ctx[seq_slot][seq_row]<=0;square_ctx[seq_slot][seq_row]<=0;
                    d_ctx[seq_slot][seq_row]<=0;v_ctx[seq_slot][seq_row]<=0;
                end
            end
        end else begin
            stat_done_valid<=0;
            if(x_accept)begin
                pending_valid<=1;pending_addr<=x_addr;pending_data<=x_data;
                if(x_addr[4:0]!=expected_pair[x_addr[6:5]])protocol_error<=1;
                else if(x_addr[4:0]==31)expected_pair[x_addr[6:5]]<=0;
                else expected_pair[x_addr[6:5]]<=expected_pair[x_addr[6:5]]+1'b1;
                for(seq_row=0;seq_row<2;seq_row=seq_row+1)begin
                    sum_acc[x_addr[6:5]][seq_row]<=final_s[seq_row];
                    square_acc[x_addr[6:5]][seq_row]<=final_q[seq_row];
                    if(x_addr[4:0]==31)begin
                        sum_ctx[x_addr[6:5]][seq_row]<=final_s[seq_row];
                        square_ctx[x_addr[6:5]][seq_row]<=final_q[seq_row];
                        d_ctx[x_addr[6:5]][seq_row]<=final_d[seq_row];
                        v_ctx[x_addr[6:5]][seq_row]<=final_v[seq_row];
                        constant_ctx[x_addr[6:5]][seq_row]<=final_constant[seq_row];
                        error_ctx[x_addr[6:5]][seq_row*3+:3]<=final_error[seq_row*3+:3];
                    end
                end
            end else if(pending_valid)begin
                pending_valid<=0;
                for(seq_row=0;seq_row<2;seq_row=seq_row+1)begin
                    physical_row=seq_row+2;
                    sum_acc[pending_addr[6:5]][physical_row]<=final_s[seq_row];
                    square_acc[pending_addr[6:5]][physical_row]<=final_q[seq_row];
                    if(pending_addr[4:0]==31)begin
                        sum_ctx[pending_addr[6:5]][physical_row]<=final_s[seq_row];
                        square_ctx[pending_addr[6:5]][physical_row]<=final_q[seq_row];
                        d_ctx[pending_addr[6:5]][physical_row]<=final_d[seq_row];
                        v_ctx[pending_addr[6:5]][physical_row]<=final_v[seq_row];
                        constant_ctx[pending_addr[6:5]][physical_row]<=final_constant[seq_row];
                        error_ctx[pending_addr[6:5]][physical_row*3+:3]<=final_error[seq_row*3+:3];
                    end
                end
                if(pending_addr[4:0]==31)begin
                    if(!request_ok)protocol_error<=1;
                    else begin stat_done_valid<=1;stat_done_slot<=pending_addr[6:5];end
                end
            end
        end
    end
endmodule
