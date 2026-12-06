// Two committed transport slots. CPU_FILL and atomic descriptor publication
// belong to the producer adapter; no source may be overwritten until ack_fire.
// One descriptor per client remains live until all reads and internal payload
// acceptance have drained. A future epoch can occupy at most one slot.
module kwt_block_slot_credit #(
 parameter GEN_BITS=32
)(
 input clk,rst_n,clear_error,input [15:0] active_epoch,
 input submit_valid,output submit_ready,input submit_slot,
 input [15:0] submit_epoch,input [31:0] submit_generation,
 input [3:0] submit_block,input [15:0] submit_bytes,input [7:0] submit_packets,
 output reg reject_valid,output reg [2:0] reject_reason,
 input [1:0] take_valid,output reg [1:0] take_ready,
 input [3:0] take_block[0:1],output reg [1:0] take_slot,
 output [15:0] take_epoch[0:1],output [31:0] take_generation[0:1],
 input [1:0] read_issue,read_response,complete,client_idle,
 input [15:0] complete_epoch[0:1],input [31:0] complete_generation[0:1],
 input abort_valid,input [15:0] abort_epoch,input abort_quiescent,
 output reg ack_valid,input ack_ready,output reg ack_slot,
 output reg [15:0] ack_epoch,output reg [31:0] ack_generation,
 output reg [3:0] ack_block,output reg ack_aborted,
 output [2:0] state0,state1,output [15:0] slot0_epoch,slot1_epoch,output reg protocol_error
);
 localparam FREE=0,READY=1,DMA_READ=2,ACK_PENDING=3;
 reg [2:0] state[0:1];
 reg [15:0] epoch[0:1];reg [31:0] generation[0:1],last_generation[0:1];
 reg [3:0] block_id[0:1];reg [1:0] aborted,abort_safe;
 reg [1:0] client_active,client_slot,done_seen;
 reg [7:0] issued[0:1],returned[0:1];
 reg next_ack;
 assign state0=state[0];assign state1=state[1];
 assign slot0_epoch=epoch[0];assign slot1_epoch=epoch[1];
 assign submit_ready=rst_n && !abort_valid;
 function automatic [31:0] next_generation(input [31:0] current);
  reg [GEN_BITS-1:0] next_value;
  begin next_value=GEN_BITS'(current)+1'b1;next_generation=next_value==0?32'd1:32'(next_value);end
 endfunction
 wire future0=state[0]!=FREE && epoch[0]==active_epoch+16'h0100;
 wire future1=state[1]!=FREE && epoch[1]==active_epoch+16'h0100;
 reg [2:0] submit_rejection;
 always @* begin
  submit_rejection=0;
  if(state[submit_slot]!=FREE)submit_rejection=1;
  else if(submit_epoch!=active_epoch && submit_epoch!=active_epoch+16'h0100)submit_rejection=2;
  else if(submit_generation!=next_generation(last_generation[submit_slot]))submit_rejection=3;
  else if(submit_block>=12 || submit_bytes!=4608 || submit_packets!=128)submit_rejection=4;
  else if(submit_epoch!=active_epoch && (future0 || future1))submit_rejection=5;
 end
 always @* begin
  take_ready=0;take_slot=0;
  for(integer c=0;c<2;c=c+1)begin
   for(integer s=0;s<2;s=s+1)begin
    if(rst_n && !abort_valid && !client_active[c] && !take_ready[c] && state[s]==READY && !aborted[s] &&
       epoch[s]==active_epoch && block_id[s]==take_block[c] &&
       !(c==1 && take_valid[0] && take_ready[0] && int'(take_slot[0])==s))begin
     take_ready[c]=1;take_slot[c]=1'(s);
    end
   end
  end
 end
 generate for(genvar c=0;c<2;c=c+1)begin: identity
  assign take_epoch[c]=epoch[take_slot[c]];
  assign take_generation[c]=generation[take_slot[c]];
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)begin
   for(integer s=0;s<2;s=s+1)begin state[s]<=FREE;epoch[s]<=0;generation[s]<=0;last_generation[s]<=0;block_id[s]<=0;issued[s]<=0;returned[s]<=0;end
   aborted<=0;abort_safe<=0;client_active<=0;client_slot<=0;done_seen<=0;
   reject_valid<=0;reject_reason<=0;protocol_error<=0;ack_valid<=0;ack_slot<=0;
   ack_epoch<=0;ack_generation<=0;ack_block<=0;ack_aborted<=0;next_ack<=0;
  end else begin
   if(clear_error)protocol_error<=0;
   reject_valid<=0;
   if(submit_valid && submit_ready)begin
    if(submit_rejection!=0)begin reject_valid<=1;reject_reason<=submit_rejection;end
    else begin
     state[submit_slot]<=READY;epoch[submit_slot]<=submit_epoch;generation[submit_slot]<=submit_generation;
     block_id[submit_slot]<=submit_block;aborted[submit_slot]<=0;abort_safe[submit_slot]<=0;
    end
   end
   for(integer c=0;c<2;c=c+1)begin
    if(take_valid[c] && take_ready[c])begin
     state[take_slot[c]]<=DMA_READ;client_active[c]<=1;client_slot[c]<=take_slot[c];
     issued[c]<=0;returned[c]<=0;done_seen[c]<=0;
    end
    if(client_active[c])begin
     if(read_issue[c])begin
      if(issued[c]>=144 || aborted[client_slot[c]])protocol_error<=1;
      else issued[c]<=issued[c]+1'b1;
     end
     if(read_response[c])begin
      if(int'(returned[c])>=int'(issued[c])+int'(read_issue[c]))protocol_error<=1;
      else returned[c]<=returned[c]+1'b1;
     end
     if(complete[c])begin
      if(complete_epoch[c]==epoch[client_slot[c]] && complete_generation[c]==generation[client_slot[c]])done_seen[c]<=1;
      else protocol_error<=1;
     end
     if(client_idle[c] && !read_issue[c] && !read_response[c] &&
        ((aborted[client_slot[c]] && abort_safe[client_slot[c]] && issued[c]==returned[c]) ||
         (!aborted[client_slot[c]] && done_seen[c] && issued[c]==144 && returned[c]==144)))begin
      state[client_slot[c]]<=ACK_PENDING;client_active[c]<=0;done_seen[c]<=0;
     end
    end else if(read_issue[c] || read_response[c] || complete[c])protocol_error<=1;
   end
   if(abort_valid)begin
    for(integer s=0;s<2;s=s+1)if(state[s]!=FREE && epoch[s]==abort_epoch)begin
     aborted[s]<=1;
     if(abort_quiescent)abort_safe[s]<=1;
    end
   end
   // Quiescence is sticky per accepted abort. The producer must stop commits
   // before raising it; client_idle separately proves DMA/internal drainage.
   for(integer s=0;s<2;s=s+1)begin
    if(aborted[s] && abort_quiescent)abort_safe[s]<=1;
    if(state[s]==READY && aborted[s] && abort_safe[s])state[s]<=ACK_PENDING;
   end
   if(ack_valid)begin
    if(ack_ready)begin
     state[ack_slot]<=FREE;last_generation[ack_slot]<=ack_generation;
     aborted[ack_slot]<=0;abort_safe[ack_slot]<=0;ack_valid<=0;next_ack<=!ack_slot;
    end
   end else begin
    if(state[next_ack]==ACK_PENDING || state[!next_ack]==ACK_PENDING)begin
     ack_slot<=state[next_ack]==ACK_PENDING?next_ack:!next_ack;
     ack_epoch<=epoch[state[next_ack]==ACK_PENDING?next_ack:!next_ack];
     ack_generation<=generation[state[next_ack]==ACK_PENDING?next_ack:!next_ack];
     ack_block<=block_id[state[next_ack]==ACK_PENDING?next_ack:!next_ack];
     ack_aborted<=aborted[state[next_ack]==ACK_PENDING?next_ack:!next_ack];
     ack_valid<=1;
    end
   end
  end
 end
endmodule
