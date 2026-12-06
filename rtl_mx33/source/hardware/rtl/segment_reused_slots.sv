// Two logical weight slots in disjoint existing bank pairs. Storage is supplied
// by the engine; all physical-port arbitration remains explicit and backpressured.
module segment_reused_slots(
 input clk,rst_n,invalidate,input [15:0] epoch,
 input alloc_valid,output alloc_ready,input alloc_slot,input [15:0] alloc_epoch,
 input [3:0] alloc_op,input [7:0] alloc_length,
 input fill_valid,output fill_ready,input fill_slot,input [15:0] fill_epoch,
 input [263:0] fill_data,input fill_last,fill_error,
 input take_valid,output take_ready,input [3:0] take_op,
 output m_valid,input m_ready,output [263:0] m_data,output m_last,
 output reg fault,output [2:0] state0,state1,
 output mem_rvalid,input mem_rready,output [3:0] mem_rbank,output [6:0] mem_raddr,input [263:0] mem_rdata,
 output mem_wvalid,input mem_wready,output [3:0] mem_wbank,output [6:0] mem_waddr,output [263:0] mem_wdata
);
 localparam FREE=0,FILLING=1,READY=2,READING=3,DRAINING=4;
 reg [2:0] state[0:1];reg [15:0] owner[0:1];reg [3:0] op[0:1];
 reg [7:0] length[0:1],filled[0:1],issued,retired;
 reg active,selected,pending,full;reg [263:0] carry;
 wire fill_owned=!invalidate && !fault && state[fill_slot]==FILLING && fill_epoch==epoch && owner[fill_slot]==epoch;
 assign alloc_ready=!invalidate && !fault && state[alloc_slot]==FREE && alloc_epoch==epoch && alloc_length>0 && alloc_length<=128;
 assign fill_ready=fill_owned && mem_wready;
 assign mem_wvalid=fill_valid && fill_owned;
 assign mem_wbank=4'd6+{2'b0,fill_slot,1'b0}+{3'b0,filled[fill_slot][6]};
 assign mem_waddr={1'b0,filled[fill_slot][5:0]};assign mem_wdata=fill_data;
 wire found0=state[0]==READY && owner[0]==epoch && op[0]==take_op;
 wire found1=state[1]==READY && owner[1]==epoch && op[1]==take_op;
 assign take_ready=!invalidate && !fault && !active && (found0 || found1);
 assign mem_rvalid=active && !pending && !full && issued<length[selected] && !fault && !invalidate;
 assign mem_rbank=4'd6+{2'b0,selected,1'b0}+{3'b0,issued[6]};
 assign mem_raddr={1'b0,issued[5:0]};
 assign m_valid=full && active && !invalidate && !fault && owner[selected]==epoch;
 assign m_data=carry;assign m_last=retired+1'b1==length[selected];
 assign state0=state[0];assign state1=state[1];
 always @(posedge clk)begin
  if(!rst_n || invalidate)begin
   state[0]<=FREE;state[1]<=FREE;owner[0]<=0;owner[1]<=0;op[0]<=0;op[1]<=0;
   length[0]<=0;length[1]<=0;filled[0]<=0;filled[1]<=0;issued<=0;retired<=0;
   active<=0;selected<=0;pending<=0;full<=0;carry<=0;fault<=0;
  end else begin
   if(alloc_valid && alloc_ready)begin state[alloc_slot]<=FILLING;owner[alloc_slot]<=alloc_epoch;op[alloc_slot]<=alloc_op;length[alloc_slot]<=alloc_length;filled[alloc_slot]<=0;end
   if(fill_valid && fill_ready)begin
    filled[fill_slot]<=filled[fill_slot]+1'b1;
    if(fill_error || fill_last!=(filled[fill_slot]+1'b1==length[fill_slot]))fault<=1;
    else if(fill_last)state[fill_slot]<=READY;
   end
   if(take_valid && take_ready)begin selected<=!found0;active<=1;issued<=0;retired<=0;state[!found0]<=READING;end
   if(mem_rvalid && mem_rready)begin pending<=1;issued<=issued+1'b1;if(issued+1'b1==length[selected])state[selected]<=DRAINING;end
   if(pending)begin carry<=mem_rdata;pending<=0;full<=1;end
   if(m_valid && m_ready)begin
    full<=0;retired<=retired+1'b1;
    if(m_last)begin active<=0;state[selected]<=FREE;end
   end
  end
 end
endmodule
