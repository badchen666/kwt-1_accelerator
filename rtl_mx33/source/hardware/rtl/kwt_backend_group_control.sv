// Control-only candidate for 16-row Wo/FFN groups. No operand/result payload.
// Progress bits mean: bank operands drained, results consumed, quantization
// status drained, scratch writes committed. Tags guard all stage transitions.
module kwt_backend_group_control(
 input clk,rst_n,start_valid,output start_ready,input [15:0] start_epoch,input cancel,
 input v_done,p_first_row_ready,input [6:0] q_rows_retired,
 output compute_valid,input compute_ready,output [3:0] compute_op,
 output [6:0] row_base,row_count,output [7:0] column_base,column_count,
 output [31:0] compute_tag,
 input progress_valid,input [31:0] progress_tag,input [3:0] progress_mask,
 output weight_valid,input weight_ready,output [3:0] weight_op,
 output [7:0] weight_column_base,output [7:0] weight_blocks,output [31:0] weight_tag,
 input weight_block_accepted,weight_done,input [31:0] weight_done_tag,input weight_error,
 output group_commit_valid,input group_commit_ready,
 input frontend_idle,clients_idle,matrix_quiet,
 output busy,output reg done,output reg [7:0] error,output [3:0] phase
);
 localparam IDLE=0,PV=1,WO=2,FF1=3,FF2=4,COMMIT=5,ABORT=6;
 reg [3:0] state;reg [15:0] epoch;reg [6:0] base;
 reg [2:0] tile;reg compute_active;reg [3:0] completed;
 reg weight_pending,weight_loaded;reg [31:0] pending_tag,loaded_tag;
 reg [7:0] accepted_blocks,pending_blocks;
 reg next_weight_valid;reg [3:0] next_weight_op;reg [2:0] next_weight_tile;
 wire [3:0] operation=state==PV?5:state==WO?6:state==FF1?7:8;
 wire [3:0] done_mask=completed | (progress_valid && progress_tag==compute_tag?progress_mask:4'b0);
 wire inputs_released=compute_active && done_mask[0];
 assign phase=state;assign busy=state!=IDLE;assign start_ready=state==IDLE && !cancel && frontend_idle && clients_idle && matrix_quiet;
 assign row_base=base;assign row_count=base<=83?7'd16:7'd99-base;
 assign compute_op=operation;
 assign column_base=state==FF1?{tile[1:0],6'b0}:state==FF2?{2'b0,tile,3'b0}:8'b0;
 assign column_count=state==FF1?64:state==FF2?8:64;
 assign compute_tag={epoch,base,operation,tile,2'b0};
 wire dependencies=state==PV?(v_done && p_first_row_ready):q_rows_retired>=base+row_count;
 wire current_weight=state==PV || (weight_loaded && loaded_tag==compute_tag);
 assign compute_valid=state>=PV && state<=FF2 && !compute_active && dependencies && current_weight && !cancel;
 assign group_commit_valid=state==COMMIT && !weight_pending && !cancel;
 always @* begin
  next_weight_valid=0;next_weight_op=0;next_weight_tile=0;
  if(state==PV)begin next_weight_valid=1;next_weight_op=6;end
  else if(state>=WO && state<=FF2 && !compute_active)begin
   next_weight_valid=1;next_weight_op=operation;next_weight_tile=tile;
  end else if(inputs_released)begin
   if(state==WO)begin next_weight_valid=1;next_weight_op=7;end
   else if(state==FF1)begin next_weight_valid=1;next_weight_op=tile==3?8:7;next_weight_tile=tile==3?0:tile+1'b1;end
   else if(state==FF2 && tile!=7)begin next_weight_valid=1;next_weight_op=8;next_weight_tile=tile+1'b1;end
  end
 end
 assign weight_tag={epoch,base,next_weight_op,next_weight_tile,2'b0};
 assign weight_op=next_weight_op;
 assign weight_column_base=next_weight_op==7?{next_weight_tile[1:0],6'b0}:next_weight_op==8?{2'b0,next_weight_tile,3'b0}:8'b0;
 assign weight_blocks=next_weight_op==8?8'd64:8'd128;
 // Wo/FF1/FF2 reuse WV addresses110..125. Even a speculative Wo preload
 // must wait until V's last weight/input consumer has released this region.
 assign weight_valid=next_weight_valid && (state!=PV || v_done) && !weight_pending && !(weight_loaded && loaded_tag==weight_tag) && !cancel;
 wire compute_fire=compute_valid && compute_ready,weight_fire=weight_valid && weight_ready;
 wire bad_progress=progress_valid && (!compute_active || progress_tag!=compute_tag);
 wire bad_weight=(weight_done && (!weight_pending || weight_done_tag!=pending_tag || accepted_blocks+{7'b0,weight_block_accepted}!=pending_blocks)) ||
                 (weight_block_accepted && (!weight_pending || accepted_blocks>=pending_blocks)) || weight_error;
 always @(posedge clk)begin
  if(!rst_n)begin
   state<=IDLE;epoch<=0;base<=0;tile<=0;compute_active<=0;completed<=0;
   weight_pending<=0;weight_loaded<=0;pending_tag<=0;loaded_tag<=0;accepted_blocks<=0;pending_blocks<=0;done<=0;error<=0;
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    state<=PV;epoch<=start_epoch;base<=0;tile<=0;compute_active<=0;completed<=0;weight_pending<=0;weight_loaded<=0;error<=0;
   end else if(busy)begin
    if(state!=ABORT)begin
     if(compute_fire)begin compute_active<=1;completed<=0;end
     if(progress_valid && compute_active && progress_tag==compute_tag)completed<=done_mask;
     if(weight_fire)begin weight_pending<=1;weight_loaded<=0;pending_tag<=weight_tag;pending_blocks<=weight_blocks;accepted_blocks<=0;end
     if(weight_block_accepted && weight_pending)accepted_blocks<=accepted_blocks+1'b1;
     if(weight_done && !bad_weight)begin weight_pending<=0;weight_loaded<=1;loaded_tag<=pending_tag;end
     if(compute_active && (&done_mask))begin
      compute_active<=0;completed<=0;
      if(state==PV)begin state<=WO;tile<=0;end
      else if(state==WO)begin state<=FF1;tile<=0;end
      else if(state==FF1)begin if(tile==3)begin state<=FF2;tile<=0;end else tile<=tile+1'b1;end
      else if(state==FF2)begin if(tile==7)begin state<=COMMIT;tile<=0;end else tile<=tile+1'b1;end
     end
     if(group_commit_valid && group_commit_ready)begin
      weight_loaded<=0;
      if(base+row_count==99)begin state<=IDLE;done<=1;end
      else begin base<=base+row_count;tile<=0;state<=PV;end
     end
     if(cancel || bad_progress || bad_weight)begin state<=ABORT;error<=cancel?8:bad_weight?5:6;end
    end else if(frontend_idle && clients_idle && matrix_quiet)begin
     state<=IDLE;done<=1;compute_active<=0;completed<=0;weight_pending<=0;weight_loaded<=0;
    end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n && busy && state!=ABORT)begin
  if(compute_fire && (base>=99 || row_count==0 || base+row_count>99))$fatal(1,"backend group range");
  if(weight_fire && compute_active && !inputs_released && state!=PV)$fatal(1,"weight overwritten before last operand");
  if(weight_fire && state==PV && !v_done)$fatal(1,"WV overwritten before final V consumer");
 end
`endif
endmodule
