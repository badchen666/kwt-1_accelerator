// Five-client E1 write arbiter. Client 4 writes packed R1 FX16 beats.
module encoder_e1_write_arbiter (
    input wire clk,rst_n,input wire [4:0] req_valid,output reg [4:0] req_ready,
    input wire [159:0] req_addr,input wire [1279:0] req_data,input wire [159:0] req_strb,
    input wire [4:0] req_last,input wire [9:0] req_priority,
    output reg mem_req_valid,input wire mem_req_ready,output reg [31:0] mem_req_addr,
    output reg [255:0] mem_req_data,output reg [31:0] mem_req_strb,output reg mem_req_last,
    output reg [4:0] grant_onehot
);
    reg [2:0] selected,hold_client;reg selected_valid,hold_valid;reg [1:0] best_priority;integer i;
    always @*begin
        selected=0;selected_valid=0;best_priority=0;
        if(hold_valid)begin selected=hold_client;selected_valid=1;end
        else for(i=0;i<5;i=i+1)if(req_valid[i]&&(!selected_valid||req_priority[i*2+:2]>best_priority))begin
            selected=i[2:0];selected_valid=1;best_priority=req_priority[i*2+:2];end
        mem_req_valid=selected_valid;mem_req_addr=0;mem_req_data=0;mem_req_strb=0;mem_req_last=0;
        req_ready=0;grant_onehot=0;
        if(selected_valid)begin
            mem_req_addr=req_addr[selected*32+:32];mem_req_data=req_data[selected*256+:256];
            mem_req_strb=req_strb[selected*32+:32];mem_req_last=req_last[selected];
            req_ready[selected]=mem_req_ready;grant_onehot[selected]=mem_req_ready;
        end
    end
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin hold_valid<=0;hold_client<=0;end
        else if(hold_valid)begin if(mem_req_ready)hold_valid<=0;end
        else if(mem_req_valid&&!mem_req_ready)begin hold_valid<=1;hold_client<=selected;end
    end
endmodule
