// Owner/ready state for the five double-buffered A operands already inside
// kwt_h16_matrix. Payload is never duplicated here. A slot retires on the
// matrix's last accepted operand, independently of downstream result credit.
module kwt_a_row_control(
 input clk,rst_n,input ff_restart,input [6:0] ff_row_base,output [6:0] active_rows[0:4],input [7:0] epoch,input [3:0] version,
 input p_valid,output p_ready,input [2:0] p_group,input [6:0] p_row,input [2:0] p_block,input [263:0] p_data,
 output a_valid,input a_ready,output [2:0] a_group,output a_slot,output [2:0] a_block,output [263:0] a_data,
 output [4:0] cmd_valid,input [4:0] cmd_ready,output [3:0] cmd_op[0:4],output [6:0] cmd_row[0:4],
 output [7:0] cmd_epoch[0:4],output [3:0] cmd_version[0:4],output [4:0] cmd_slot,
 input [4:0] input_done,input [4:0] allow_command,
 output reg error,output [6:0] rows_issued[0:4],output [1:0] slot_writable[0:4]
);
 reg [1:0] occupied[0:4],ready[0:4];reg [6:0] owner[0:4][0:1],next_row[0:4],active_row[0:4];
 reg [7:0] blocks[0:4][0:1];
 reg [4:0] in_use;
 wire legal=p_group<5 && p_row<99 && p_block<(p_group==1?4:p_group==4?8:2);
 wire slot_available=legal && slot_writable[p_group][p_row[0]] && (!occupied[p_group][p_row[0]] || owner[p_group][p_row[0]]==p_row);
 assign a_valid=p_valid && slot_available && !error;
 assign p_ready=slot_available && a_ready && !error;
 assign a_group=p_group;assign a_slot=p_row[0];assign a_block=p_block;assign a_data=p_data;
 generate for(genvar g=0;g<5;g=g+1)begin: commands
  assign cmd_valid[g]=next_row[g]<99 && ready[g][next_row[g][0]] && allow_command[g] && !error;
  assign cmd_op[g]=4+g;assign cmd_row[g]=next_row[g];assign cmd_epoch[g]=epoch;assign cmd_version[g]=version;assign cmd_slot[g]=next_row[g][0];
  assign rows_issued[g]=next_row[g];assign active_rows[g]=active_row[g];
  for(genvar s=0;s<2;s=s+1)begin: slots
   assign slot_writable[g][s]=!occupied[g][s] || (!ready[g][s] && !(in_use[g] && active_row[g][0]==s));
  end
 end endgenerate
 integer state_group,slot;
 always @(posedge clk)begin
  if(!rst_n)begin
   error<=0;in_use<=0;
   for(state_group=0;state_group<5;state_group=state_group+1)begin
    occupied[state_group]<=0;ready[state_group]<=0;next_row[state_group]<=0;active_row[state_group]<=0;
    for(slot=0;slot<2;slot=slot+1)begin owner[state_group][slot]<=0;blocks[state_group][slot]<=0;end
   end
  end else begin
   for(state_group=0;state_group<5;state_group=state_group+1)begin
    if(cmd_valid[state_group] && cmd_ready[state_group])begin in_use[state_group]<=1;active_row[state_group]<=next_row[state_group];next_row[state_group]<=next_row[state_group]+1'b1;ready[state_group][next_row[state_group][0]]<=0;end
    if(input_done[state_group])begin in_use[state_group]<=0;occupied[state_group][active_row[state_group][0]]<=0;blocks[state_group][active_row[state_group][0]]<=0;end
   end
   if(p_valid && p_ready)begin
    if(!occupied[p_group][p_row[0]])begin
     occupied[p_group][p_row[0]]<=1;owner[p_group][p_row[0]]<=p_row;
     blocks[p_group][p_row[0]]<=8'b1<<p_block;
    end else if(blocks[p_group][p_row[0]][p_block])error<=1;
    else blocks[p_group][p_row[0]][p_block]<=1;
    if(((!occupied[p_group][p_row[0]]?8'b0:blocks[p_group][p_row[0]]) | (8'b1<<p_block))==
       (p_group==1?8'h0f:p_group==4?8'hff:8'h03))ready[p_group][p_row[0]]<=1;
   end
   if(p_valid && !legal)error<=1;
   if(p_valid && legal && p_row<next_row[p_group])error<=1;
   if(ff_restart)begin
    occupied[3]<=0;ready[3]<=0;next_row[3]<=ff_row_base;active_row[3]<=ff_row_base;in_use[3]<=0;
    for(integer slot_index=0;slot_index<2;slot_index=slot_index+1)begin owner[3][slot_index]<=0;blocks[3][slot_index]<=0;end
   end
  end
 end
endmodule
