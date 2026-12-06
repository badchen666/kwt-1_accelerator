// Backend row/tile operand ingress. The 264-bit hold is the original primary
// projection ingress, leased only after its final V read; no data register here.
module kwt_backend_operands(
 input clk,rst_n,start_valid,output start_ready,input [3:0] start_op,
 input [6:0] start_row_base,start_row_count,input [7:0] start_epoch,input [3:0] start_version,
 input cancel,output busy,output reg done,output reg [7:0] error,
 output read_valid,input read_ready,output [2:0] read_bank,output [6:0] read_address,input [263:0] read_data,
 input [263:0] reused_hold_data,output reused_hold_write,output [263:0] reused_hold_wdata,
 output a_valid,input a_ready,output [2:0] a_group,output a_slot,output [2:0] a_block,output [263:0] a_data,
 output cmd_valid,input cmd_ready,output [2:0] cmd_group,output [3:0] cmd_op,output [6:0] cmd_row,
 output [7:0] cmd_epoch,output [3:0] cmd_version,output cmd_slot,input input_done
);
 localparam IDLE=0,RUN=1,ABORT=2;
 reg [1:0] state;reg [3:0] op,version;reg [7:0] epoch;
 reg [6:0] base,limit,load_row,command_row,active_row;
 reg [2:0] block_index;reg [1:0] slot_busy,slot_full;
 reg command_pending,read_pending,hold_full;
 wire [3:0] blocks_per_row=op==8?8:2;
 wire a_fire=a_valid && a_ready;
 wire last_a_block={1'b0,block_index}+1'b1==blocks_per_row;
 wire [6:0] next_read_row=load_row+7'(a_fire && last_a_block);
 wire [2:0] next_read_block=a_fire?(last_a_block?3'b0:block_index+1'b1):block_index;
 wire [7:0] layout_index=op==8?8'((int'(next_read_row)-int'(base))*8+int'(next_read_block)):
                                    8'((int'(next_read_row)-int'(base))*2+int'(next_read_block));
 wire layout_legal;
 kwt_backend_bank_layout layout(.kind(op==8?3'd2:3'd0),.index(layout_index),.weight_64_blocks(1'b0),
  .legal(layout_legal),.bank(read_bank),.address(read_address));
 assign busy=state!=IDLE;assign start_ready=state==IDLE && !cancel;
 // A consumes the one-cycle bank return directly. If A stalls, that return
 // moves into the original projection hold. Pop and next read can coincide;
 // this preserves one return credit without an additional payload slot.
 assign read_valid=state==RUN && !cancel && next_read_row<limit &&
                   !slot_busy[next_read_row[0]] && ((!read_pending && !hold_full) || a_ready) && layout_legal;
 assign reused_hold_write=read_pending && !a_ready;
 assign reused_hold_wdata=read_data;
 assign a_valid=state==RUN && !cancel && (read_pending || hold_full);
 assign a_data=read_pending?read_data:reused_hold_data;assign a_slot=load_row[0];assign a_block=block_index;
 assign a_group=op==6?2:op==7?3:4;
 assign cmd_valid=state==RUN && !cancel && command_row<limit && slot_full[command_row[0]] && !command_pending;
 assign cmd_group=a_group;assign cmd_op=op;assign cmd_row=command_row;
 assign cmd_epoch=epoch;assign cmd_version=version;assign cmd_slot=command_row[0];
 wire legal_job=start_op>=6 && start_op<=8 && start_row_count!=0 && start_row_count<=16 &&
                start_row_base<99 && {1'b0,start_row_base}+{1'b0,start_row_count}<=99;
 always @(posedge clk)begin
  if(!rst_n)begin
   state<=IDLE;op<=0;version<=0;epoch<=0;base<=0;limit<=0;load_row<=0;command_row<=0;active_row<=0;
   block_index<=0;slot_busy<=0;slot_full<=0;command_pending<=0;read_pending<=0;hold_full<=0;done<=0;error<=0;
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    state<=legal_job?RUN:ABORT;error<=legal_job?0:3;op<=start_op;version<=start_version;epoch<=start_epoch;
    base<=start_row_base;limit<=start_row_base+start_row_count;load_row<=start_row_base;command_row<=start_row_base;
    block_index<=0;slot_busy<=0;slot_full<=0;command_pending<=0;read_pending<=0;hold_full<=0;
   end else if(busy)begin
    read_pending<=read_valid && read_ready;
    if(read_pending)hold_full<=!a_ready;
    if(input_done && command_pending)begin command_pending<=0;slot_busy[active_row[0]]<=0;end
    if(state==RUN)begin
     if(a_valid && a_ready)begin
      hold_full<=0;
      if({1'b0,block_index}+1'b1==blocks_per_row)begin
       block_index<=0;slot_busy[load_row[0]]<=1;slot_full[load_row[0]]<=1;load_row<=load_row+1'b1;
      end else block_index<=block_index+1'b1;
     end
     if(cmd_valid && cmd_ready)begin
      slot_full[command_row[0]]<=0;active_row<=command_row;command_pending<=1;command_row<=command_row+1'b1;
     end
     if(load_row==limit && command_row==limit && slot_busy==0 && !command_pending && !read_pending && !hold_full)begin state<=IDLE;done<=1;end
     if(cancel)begin state<=ABORT;error<=8;end
    end else if(!read_pending && !command_pending)begin
     state<=IDLE;done<=1;hold_full<=0;slot_busy<=0;slot_full<=0;
    end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n && busy)begin
  if(read_pending && hold_full)$fatal(1,"backend ingress reused hold overwritten");
  if(input_done && !command_pending)$fatal(1,"backend input completion without owner");
  if(a_valid && a_ready && slot_busy[load_row[0]])$fatal(1,"backend live A slot overwritten");
 end
`endif
endmodule
