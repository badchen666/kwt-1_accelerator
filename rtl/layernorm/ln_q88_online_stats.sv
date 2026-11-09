// Two-row LN64 online S/Q and variance engine for the 2x2 Encoder.
// Four signed Q8.8 lanes are accumulated per accepted column pair.
module ln_q88_online_stats (
    input wire clk,input wire rst_n,
    input wire x_accept,input wire [6:0] x_addr,input wire [63:0] x_data,
    input wire stat_req_valid,output wire stat_req_ready,input wire [1:0] stat_req_slot,
    output reg stat_done_valid,output reg [1:0] stat_done_slot,
    input wire [1:0] stat_context_slot,
    output reg [43:0] stat_context_s,output reg [73:0] stat_context_q,
    output reg [85:0] stat_context_d,output reg [87:0] stat_context_v,
    output reg [1:0] stat_context_constant,output reg [5:0] stat_context_error,
    output reg protocol_error,output wire busy
);
    localparam [2:0] ERR_OK=3'd0,ERR_INTERNAL=3'd6;
    reg signed [21:0] sum_acc[0:3][0:1],sum_ctx[0:3][0:1];
    reg [36:0] square_acc[0:3][0:1],square_ctx[0:3][0:1];
    reg [42:0] d_ctx[0:3][0:1];
    reg [43:0] v_ctx[0:3][0:1];
    reg [1:0] constant_ctx[0:3];
    reg [5:0] error_ctx[0:3];
    reg [4:0] expected_pair[0:3];
    reg signed [31:0] lane_square[0:3];
    reg signed [21:0] pair_sum[0:1],final_s[0:1];
    reg [36:0] pair_square[0:1],final_q[0:1];
    reg signed [43:0] final_s_square[0:1];
    reg [42:0] shifted_q[0:1],final_d[0:1];
    reg signed [44:0] variance_middle[0:1];
    reg [43:0] final_v[0:1];
    reg [1:0] final_constant;
    reg [5:0] final_error;
    integer row;
    always @* begin
        for(row=0;row<2;row=row+1)begin
            lane_square[row*2]=$signed(x_data[row*32+:16])*$signed(x_data[row*32+:16]);
            lane_square[row*2+1]=$signed(x_data[row*32+16+:16])*$signed(x_data[row*32+16+:16]);
            pair_sum[row]={{6{x_data[row*32+15]}},x_data[row*32+:16]}+
                {{6{x_data[row*32+31]}},x_data[row*32+16+:16]};
            pair_square[row]={5'd0,lane_square[row*2][31:0]}+{5'd0,lane_square[row*2+1][31:0]};
            if(x_addr[4:0]==0)begin final_s[row]=pair_sum[row];final_q[row]=pair_square[row];end
            else begin
                final_s[row]=sum_acc[x_addr[6:5]][row]+pair_sum[row];
                final_q[row]=square_acc[x_addr[6:5]][row]+pair_square[row];
            end
            final_s_square[row]=final_s[row]*final_s[row];
            shifted_q[row]={final_q[row],6'd0};
            variance_middle[row]=$signed({2'b00,shifted_q[row]})-$signed({1'b0,final_s_square[row]});
            if(variance_middle[row][44]||variance_middle[row][43])begin
                final_d[row]=0;final_v[row]=0;final_constant[row]=0;final_error[row*3+:3]=ERR_INTERNAL;
            end else begin
                final_d[row]=variance_middle[row][42:0];
                final_v[row]={1'b0,variance_middle[row][42:0]}+44'd268;
                final_constant[row]=(variance_middle[row]==0);final_error[row*3+:3]=ERR_OK;
            end
        end
    end
    always @* begin
        for(row=0;row<2;row=row+1)begin
            stat_context_s[row*22+:22]=sum_ctx[stat_context_slot][row];
            stat_context_q[row*37+:37]=square_ctx[stat_context_slot][row];
            stat_context_d[row*43+:43]=d_ctx[stat_context_slot][row];
            stat_context_v[row*44+:44]=v_ctx[stat_context_slot][row];
        end
        stat_context_constant=constant_ctx[stat_context_slot];
        stat_context_error=error_ctx[stat_context_slot];
    end
    assign stat_req_ready=1'b1;
    wire request_ok=stat_req_valid&&(stat_req_slot==x_addr[6:5]);
    assign busy=stat_done_valid||(expected_pair[0]!=0)||(expected_pair[1]!=0)||
        (expected_pair[2]!=0)||(expected_pair[3]!=0);
    integer slot_index;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            stat_done_valid<=0;stat_done_slot<=0;protocol_error<=0;
            for(slot_index=0;slot_index<4;slot_index=slot_index+1)begin
                expected_pair[slot_index]<=0;constant_ctx[slot_index]<=0;error_ctx[slot_index]<=0;
                for(row=0;row<2;row=row+1)begin
                    sum_acc[slot_index][row]<=0;square_acc[slot_index][row]<=0;
                    sum_ctx[slot_index][row]<=0;square_ctx[slot_index][row]<=0;
                    d_ctx[slot_index][row]<=0;v_ctx[slot_index][row]<=0;
                end
            end
        end else begin
            stat_done_valid<=0;
            if(x_accept)begin
                if(x_addr[4:0]!=expected_pair[x_addr[6:5]])protocol_error<=1;
                else if(x_addr[4:0]==31)begin
                    if(!request_ok)protocol_error<=1;
                    else begin stat_done_valid<=1;stat_done_slot<=x_addr[6:5];end
                    expected_pair[x_addr[6:5]]<=0;
                end else expected_pair[x_addr[6:5]]<=expected_pair[x_addr[6:5]]+1'b1;
                for(row=0;row<2;row=row+1)begin
                    sum_acc[x_addr[6:5]][row]<=final_s[row];square_acc[x_addr[6:5]][row]<=final_q[row];
                    if(x_addr[4:0]==31)begin
                        sum_ctx[x_addr[6:5]][row]<=final_s[row];square_ctx[x_addr[6:5]][row]<=final_q[row];
                        d_ctx[x_addr[6:5]][row]<=final_d[row];v_ctx[x_addr[6:5]][row]<=final_v[row];
                        constant_ctx[x_addr[6:5]][row]<=final_constant[row];
                        error_ctx[x_addr[6:5]][row*3+:3]<=final_error[row*3+:3];
                    end
                end
            end
        end
    end
endmodule
