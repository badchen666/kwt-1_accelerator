// Two physically independent single-port banks. Release follows final stream
// acknowledgement; the synchronous read and output carry count as references.
module segment_pingpong #(parameter WIDTH=264,DEPTH=128,AW=$clog2(DEPTH))(
 input clk,rst_n,invalidate,input [15:0] epoch,
 input alloc_valid,output alloc_ready,input alloc_slot,input [15:0] alloc_epoch,
 input [3:0] alloc_op,input [AW:0] alloc_length,
 input fill_valid,output fill_ready,input fill_slot,input [15:0] fill_epoch,input [WIDTH-1:0] fill_data,input fill_last,input fill_error,
 input take_valid,output take_ready,input [3:0] take_op,
 output m_valid,input m_ready,output [WIDTH-1:0] m_data,output m_last,
 output reg fault,output [2:0] state0,state1
);
 localparam FREE=0,FILLING=1,READY=2,READING=3,DRAINING=4;
 reg [2:0] state[0:1];reg [15:0] owner[0:1];reg [3:0] op[0:1];
 reg [AW:0] length[0:1],filled[0:1];
 reg selected,active,pending;reg [AW:0] issued,retired;
 wire [WIDTH-1:0] q[0:1];
 wire rd=active && (!pending || m_ready) && issued<length[selected];
 wire fire=m_valid && m_ready;
 assign alloc_ready=!invalidate && !fault && state[alloc_slot]==FREE && alloc_epoch==epoch && alloc_length>0 && alloc_length<=DEPTH;
 assign fill_ready=!invalidate && !fault && state[fill_slot]==FILLING && owner[fill_slot]==epoch && fill_epoch==epoch;
 wire found0=state[0]==READY && owner[0]==epoch && op[0]==take_op;
 wire found1=state[1]==READY && owner[1]==epoch && op[1]==take_op;
 assign take_ready=!invalidate && !fault && !active && (found0 || found1);
 assign m_valid=pending && active && !invalidate && !fault && owner[selected]==epoch;
 assign m_data=q[selected];assign m_last=retired+1'b1==length[selected];
 assign state0=state[0];assign state1=state[1];
 generate for(genvar b=0;b<2;b=b+1)begin: banks
  pipeline_sram_1r1w #(.WIDTH(WIDTH),.DEPTH(DEPTH),.DUAL_PORT(0)) memory(
   .clk(clk),.read_en(rd && selected==b),.read_address(issued[AW-1:0]),.read_data(q[b]),
   .write_en(fill_valid && fill_ready && fill_slot==b),.write_address(filled[b][AW-1:0]),
   .write_data(fill_data),.write_mask({WIDTH{1'b1}}));
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n || invalidate)begin
   state[0]<=FREE;state[1]<=FREE;owner[0]<=0;owner[1]<=0;op[0]<=0;op[1]<=0;
   length[0]<=0;length[1]<=0;filled[0]<=0;filled[1]<=0;
   selected<=0;active<=0;pending<=0;issued<=0;retired<=0;fault<=0;
  end else begin
   if(alloc_valid && alloc_ready)begin state[alloc_slot]<=FILLING;owner[alloc_slot]<=alloc_epoch;op[alloc_slot]<=alloc_op;length[alloc_slot]<=alloc_length;filled[alloc_slot]<=0;end
   if(fill_valid && fill_ready)begin
    filled[fill_slot]<=filled[fill_slot]+1'b1;
    if(fill_error || fill_last!=(filled[fill_slot]+1'b1==length[fill_slot]))fault<=1;
    else if(fill_last)state[fill_slot]<=READY;
   end
   if(take_valid && take_ready)begin selected<=!found0;active<=1;issued<=0;retired<=0;state[!found0]<=READING;end
   if(rd)begin pending<=1;issued<=issued+1'b1;if(issued+1'b1==length[selected])state[selected]<=DRAINING;end
   if(fire && !rd)pending<=0;
   if(fire)begin retired<=retired+1'b1;if(m_last)begin active<=0;state[selected]<=FREE;end end
  end
 end
endmodule
