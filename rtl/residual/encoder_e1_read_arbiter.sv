// Seven-client read arbiter. Client 6 is the low-priority task-descriptor reader.
module encoder_e1_read_arbiter (
    input wire clk,rst_n,
    input wire [6:0] req_valid,output reg [6:0] req_ready,
    input wire [223:0] req_addr,input wire [55:0] req_tag,
    input wire [6:0] req_last,input wire [13:0] req_priority,input wire [6:0] req_credit,
    output reg mem_req_valid,input wire mem_req_ready,output reg [31:0] mem_req_addr,
    output reg [7:0] mem_req_tag,output reg mem_req_last,output reg [6:0] grant_onehot
);
    reg [5:0] high_burst_count;
    reg [2:0] selected,hold_client;
    reg selected_valid,hold_valid;
    reg [1:0] best_priority;
    always @* begin
        selected=0;selected_valid=0;best_priority=0;
        if(hold_valid)begin selected=hold_client;selected_valid=1;end
        else if(req_valid[0]&&req_credit[0])begin selected=0;selected_valid=1;end
        else begin
            if(req_valid[1]&&req_credit[1])begin selected=1;selected_valid=1;best_priority=req_priority[3:2];end
            if(req_valid[3]&&req_credit[3]&&(!selected_valid||req_priority[7:6]>best_priority))begin
                selected=3;selected_valid=1;best_priority=req_priority[7:6];end
            if(req_valid[2]&&req_credit[2]&&(!selected_valid||req_priority[5:4]>=best_priority))begin
                selected=2;selected_valid=1;best_priority=req_priority[5:4];end
            if(req_valid[4]&&req_credit[4]&&(!selected_valid||high_burst_count>=32))begin
                selected=4;selected_valid=1;end
            // Once Wc post-processing starts, its residual stream must not starve.
            if(req_valid[5]&&req_credit[5])begin selected=5;selected_valid=1;end
            if(!selected_valid&&req_valid[6]&&req_credit[6])begin selected=6;selected_valid=1;end
        end
        mem_req_valid=selected_valid;mem_req_addr=0;mem_req_tag=0;mem_req_last=0;
        req_ready=0;grant_onehot=0;
        if(selected_valid)begin
            mem_req_addr=req_addr[selected*32+:32];
            mem_req_tag={req_tag[selected*8+4+:4],req_last[selected],selected};
            mem_req_last=req_last[selected];req_ready[selected]=mem_req_ready;
            grant_onehot[selected]=mem_req_ready;
        end
    end
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin high_burst_count<=0;hold_valid<=0;hold_client<=0;end
        else begin
            if(hold_valid)begin if(mem_req_ready)hold_valid<=0;end
            else if(mem_req_valid&&!mem_req_ready)begin hold_valid<=1;hold_client<=selected;end
            if(mem_req_valid&&mem_req_ready)begin
                if(selected==4)high_burst_count<=0;
                else if(selected!=0&&high_burst_count<32)high_burst_count<=high_burst_count+1'b1;
            end
        end
    end
endmodule
