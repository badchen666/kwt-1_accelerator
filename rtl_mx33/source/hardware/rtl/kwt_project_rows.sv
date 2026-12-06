// Stage-A row producer. Load each 72-byte XQ row through three covering DMA
// beats, double-buffer A, issue sixteen-core row commands and retire two FP32
// columns per clock in row order. B weights belong to the common matrix banks.
module kwt_project_rows(output reg [6:0] retired_XQ_rows,
 input quant_fork_valid,quant_fork_commit,input [7:0] quant_fork_index,input [263:0] quant_fork_data,output quant_fork_waiting,
input backend_hold_write,input [263:0] backend_hold_wdata,output [263:0] backend_hold_data,

 input [7:0] resident_blocks_ready,output resident_read_valid,input resident_read_ready,
 output [6:0] resident_read_row,output resident_read_block,input [263:0] resident_read_data,

`ifdef KWT_V0
 output [5:0] matrix_cmd_column_base,
`endif
 input clk,rst_n,start_valid,output start_ready,input [31:0] start_input,input [3:0] start_op,input [15:0] start_tag,input cancel,
 output busy,output reg done,output reg [7:0] error,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input r_rsp_valid,output r_rsp_ready,input [255:0] r_rsp_data,input [15:0] r_rsp_tag,input r_rsp_error,
 output matrix_cmd_valid,input matrix_cmd_ready,output [3:0] matrix_cmd_op,output [6:0] matrix_cmd_row,
 output [7:0] matrix_cmd_epoch,output [3:0] matrix_cmd_version,output matrix_cmd_slot,
 input matrix_input_done,
 output a_valid,input a_ready,output a_slot,output [2:0] a_block,output [263:0] a_data,
 input [15:0] matrix_valid,output reg [15:0] matrix_ready,
 input [31:0] matrix_data[0:15],matrix_tag[0:15],input [15:0] matrix_error,
 output [31:0] o_data_extra[0:1],output o_valid,input o_ready,output [31:0] o_data[0:1],output [6:0] o_row,output [5:0] o_column[0:1]
);
 localparam IDLE=0,WAIT_SLOT=1,LOAD_START=2,LOAD=3,FINISH=4,FAIL=5;
 reg [2:0] state;
 reg [31:0] input_base;reg [3:0] op;reg [15:0] tag;
 reg [6:0] load_row,command_row,active_command,output_row;
 reg [4:0] output_pair;reg [1:0] issued,received,load_block;
 reg [1:0] slot_busy,slot_full;
`ifdef KWT_V0
 reg [5:0] column_base;reg [1:0] token_frame;
 wire narrow_v=op==3;
 wire [6:0] row_begin={token_frame,5'b0};
 wire [6:0] row_limit=narrow_v?(token_frame==3?7'd99:row_begin+7'd32):7'd99;
 assign matrix_cmd_column_base=narrow_v?column_base:6'd0;
`else
 wire [6:0] row_limit=99;
`endif
 wire child_reset=rst_n && state!=IDLE && state!=FAIL && !cancel;
 assign busy=state!=IDLE;assign start_ready=state==IDLE;
 wire [31:0] row_address=input_base+32'(load_row)*72;
 assign r_valid=0; // No projection reads from shared XQ.
 assign r_addr={row_address[31:5],5'b0}+(32'(issued)<<5);
 assign r_tag={op,load_row,3'b0,issued};
 wire unpack_start_ready,unpack_ready,unpack_valid,unpack_last,unpack_error,unpack_busy,unpack_done,unpack_status;
 assign r_rsp_ready=state==FAIL || r_rsp_error?1'b1:unpack_ready;
 // Replace the old 512-bit MX36 unpack carry with a 264-bit bank return.
 // This is the same operand ingress hold, with 248 fewer payload bits.
 reg resident_pending,resident_full;reg [263:0] resident_carry;assign backend_hold_data=resident_carry;
assign quant_fork_waiting=state==LOAD && op==1 && issued<2 && issued==load_block &&
 !resident_pending && !resident_full && quant_fork_index==8'(int'(load_row)*2+int'(issued));
 wire direct_match=quant_fork_waiting && quant_fork_valid;
 wire direct_capture=direct_match && quant_fork_commit;
 assign resident_read_valid=!direct_match && state==LOAD && issued<2 && (8'(load_row)*2+{6'b0,issued})<resident_blocks_ready && ((!resident_pending && !resident_full) || a_ready) && !cancel;
 assign resident_read_row=load_row;assign resident_read_block=issued[0];
 assign unpack_start_ready=1;assign unpack_ready=0;
 assign unpack_valid=resident_full || resident_pending;assign a_data=resident_pending?resident_read_data:resident_carry;
 assign unpack_last=load_block==1;assign unpack_error=0;assign unpack_busy=0;assign unpack_status=0;
 assign unpack_done=state==LOAD && unpack_valid && a_ready && load_block==1;
 always @(posedge clk)begin
  if(!child_reset)begin resident_pending<=0;resident_full<=0;end
  else begin
   resident_pending<=resident_read_valid && resident_read_ready;
   if(resident_pending)begin resident_carry<=resident_read_data;resident_full<=!a_ready;end
   if(direct_capture)begin resident_carry<=quant_fork_data;resident_full<=1;end
   if(a_valid && a_ready)resident_full<=0;
  end
  if(backend_hold_write)resident_carry<=backend_hold_wdata;
 end
 assign a_valid=state==LOAD && unpack_valid;
 assign a_slot=load_row[0];assign a_block={1'b0,load_block};
 // Both blocks must have arrived in the active row's A slot. During the
 // first-layer overlap, the producer watermark also guards partial X rows.
 wire command_row_committed={command_row,1'b1}<resident_blocks_ready;
 assign matrix_cmd_valid=state!=IDLE && state!=FAIL && command_row<row_limit &&
                         slot_busy[command_row[0]] && slot_full[command_row[0]] &&
                         command_row_committed && !cancel;
 assign matrix_cmd_op=op;assign matrix_cmd_row=command_row;
 assign matrix_cmd_epoch=tag[15:8];assign matrix_cmd_version=tag[3:0];assign matrix_cmd_slot=command_row[0];
 wire quad_mode=op!=3;
`ifdef KWT_V0
 wire [5:0] first_column=quad_mode?6'd0:column_base;
 wire [4:0] last_pair=quad_mode?5'd15:5'd3;
`else
 wire [5:0] first_column=0;
 wire [4:0] last_pair=quad_mode?5'd15:5'd31;
`endif
 wire [5:0] even_column=first_column+{output_pair,1'b0},odd_column=even_column+1'b1;
 wire [5:0] extra_column[0:1];
 assign extra_column[0]=even_column+6'd32;assign extra_column[1]=odd_column+6'd32;
 wire [3:0] even_core=quad_mode?{1'b0,even_column[2:0]}:even_column[3:0];
 wire [3:0] odd_core=quad_mode?{1'b0,odd_column[2:0]}:odd_column[3:0];
 wire [3:0] extra_core[0:1];
 assign extra_core[0]={1'b1,even_column[2:0]};assign extra_core[1]={1'b1,odd_column[2:0]};
 wire [31:0] even_tag={tag[15:8],tag[3:0],op,output_row,2'b0,even_column,1'b0};
 wire [31:0] odd_tag={tag[15:8],tag[3:0],op,output_row,2'b0,odd_column,1'b0};
 wire [31:0] extra_tag[0:1];
 assign extra_tag[0]={tag[15:8],tag[3:0],op,output_row,2'b0,extra_column[0],1'b0};
 assign extra_tag[1]={tag[15:8],tag[3:0],op,output_row,2'b0,extra_column[1],1'b0};
 wire tag_error=output_row<row_limit && ((matrix_valid[even_core] && matrix_tag[even_core]!=even_tag) ||
  (matrix_valid[odd_core] && matrix_tag[odd_core]!=odd_tag) || (quad_mode &&
  ((matrix_valid[extra_core[0]] && matrix_tag[extra_core[0]]!=extra_tag[0]) ||
   (matrix_valid[extra_core[1]] && matrix_tag[extra_core[1]]!=extra_tag[1]))));
 wire result_error=output_row<row_limit && ((matrix_valid[even_core] && matrix_error[even_core]) ||
  (matrix_valid[odd_core] && matrix_error[odd_core]) || (quad_mode &&
  ((matrix_valid[extra_core[0]] && matrix_error[extra_core[0]]) || (matrix_valid[extra_core[1]] && matrix_error[extra_core[1]]))));
 assign o_valid=busy && state!=FAIL && output_row<row_limit && matrix_valid[even_core] && matrix_valid[odd_core] &&
  (!quad_mode || (matrix_valid[extra_core[0]] && matrix_valid[extra_core[1]])) && !tag_error && !result_error;
 assign o_data[0]=matrix_data[even_core];assign o_data[1]=matrix_data[odd_core];
 assign o_data_extra[0]=matrix_data[extra_core[0]];assign o_data_extra[1]=matrix_data[extra_core[1]];
 assign o_row=output_row;assign o_column[0]=even_column;assign o_column[1]=odd_column;
 always @* begin
  matrix_ready=0;
  if(o_valid && o_ready)begin
   matrix_ready[even_core]=1;matrix_ready[odd_core]=1;
   if(quad_mode)begin matrix_ready[extra_core[0]]=1;matrix_ready[extra_core[1]]=1;end
  end
 end
 always @(posedge clk)begin
  if(!rst_n)begin
`ifdef KWT_V0
   column_base<=0;token_frame<=0;
`endif
   state<=IDLE;done<=0;error<=0;input_base<=0;op<=0;tag<=0;load_row<=0;command_row<=0;active_command<=0;output_row<=0;output_pair<=0;
   issued<=0;received<=0;load_block<=0;slot_busy<=0;slot_full<=0;
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
`ifdef KWT_V0
    column_base<=0;token_frame<=0;
`endif
    input_base<=start_input;op<=start_op;tag<=start_tag;load_row<=0;command_row<=0;active_command<=0;output_row<=0;output_pair<=0;
    issued<=0;received<=0;load_block<=0;slot_busy<=0;slot_full<=0;error<=0;
    if(start_input[4:0]!=0 || start_op<1 || start_op>3)begin state<=FAIL;error<=3;end
    else state<=WAIT_SLOT;
   end else if(busy)begin
    if(matrix_cmd_valid && matrix_cmd_ready)begin
     slot_full[command_row[0]]<=0;active_command<=command_row;command_row<=command_row+1'b1;
    end
    if(matrix_input_done)slot_busy[active_command[0]]<=0;
    if((resident_read_valid && resident_read_ready) || direct_capture)issued<=issued+1'b1;
    if(r_rsp_valid && r_rsp_ready)received<=received+1'b1;
    if(a_valid && a_ready)load_block<=load_block+1'b1;
    if(o_valid && o_ready)begin
     if(output_pair==last_pair)begin output_pair<=0;output_row<=output_row+1'b1;end else output_pair<=output_pair+1'b1;
    end
    case(state)
     WAIT_SLOT:if(load_row==row_limit)state<=FINISH;
               else if(!slot_busy[load_row[0]])begin slot_busy[load_row[0]]<=1;issued<=0;received<=0;load_block<=0;state<=LOAD_START;end
     LOAD_START:if(unpack_start_ready)state<=LOAD;
     LOAD:if(unpack_done)begin slot_full[load_row[0]]<=1;load_row<=load_row+1'b1;state<=WAIT_SLOT;end
     FINISH:if(output_row==row_limit && command_row==row_limit && slot_busy==0)begin
`ifdef KWT_V0
      if(narrow_v && (column_base!=56 || token_frame!=3))begin
       column_base<=column_base==56?0:column_base+8;
       if(column_base==56)begin
        token_frame<=token_frame+1'b1;load_row<=row_limit;command_row<=row_limit;output_row<=row_limit;
       end else begin load_row<=row_begin;command_row<=row_begin;output_row<=row_begin;end
       output_pair<=0;slot_full<=0;state<=WAIT_SLOT;
      end else
`endif
      begin state<=IDLE;done<=1;end
     end
     FAIL:begin state<=IDLE;done<=1;end
     default:;
    endcase
    if(state!=FAIL && ((r_rsp_valid && r_rsp_ready && (r_rsp_error || r_rsp_tag!={op,load_row,3'b0,received})) ||
       (a_valid && a_ready && unpack_error) || tag_error || result_error || cancel))begin
     state<=FAIL;error<=cancel?8:r_rsp_error?5:6;
    end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(child_reset && direct_capture)begin
  if(resident_pending || resident_full || (resident_read_valid && resident_read_ready))$fatal(1,"X quant fork collided with bank-return ownership");
  if(!quant_fork_valid || !quant_fork_commit || quant_fork_index!=8'(int'(load_row)*2+int'(load_block)))$fatal(1,"X quant fork row/block mismatch");
 end
`endif
always @(posedge clk)begin
 if(!rst_n || (start_valid && start_ready))retired_XQ_rows<=0;
 else if(matrix_input_done && op==3
`ifdef KWT_V0
 && (!narrow_v || column_base==56)
`endif
 )retired_XQ_rows<=active_command+1'b1;
end
endmodule
