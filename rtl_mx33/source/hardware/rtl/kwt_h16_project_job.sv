// S2 minimal compute job: one 64-element MXFP8 row times a 64x64 packed matrix.
// All tensors arrive through the same 256-bit/eight-credit shared-SRAM DMA path.
module kwt_h16_project_job(
 input clk,rst_n,start_valid,output start_ready,input [511:0] descriptor,input cancel,
 output reg done,output reg [7:0] error,
 output reg dma_valid,input dma_ready,output reg dma_read,output reg [31:0] dma_addr,
 output reg [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error
);
 localparam IDLE=0,PREP_B=1,READ_B=2,PREP_A=3,READ_A=4,COMMAND=5,COLLECT=6,FAIL=7;
 reg [2:0] state;
 reg [31:0] input_base,output_base,weight_base;
 reg [7:0] epoch,issued,weight_block;
 reg [3:0] inflight,writes_issued;
 reg [6:0] output_column;
 reg [1:0] a_block;
 reg [255:0] write_buffer;
 reg beat_full;
 wire fire=dma_valid && dma_ready,pop=dma_rsp_valid && dma_rsp_ready;
 wire reading=state==READ_B || state==READ_A;
 wire stop=cancel || (pop && dma_rsp_error);
 wire [7:0] beat_limit=state==READ_B?144:3;
 wire [31:0] read_base=state==READ_B?weight_base:input_base;
 assign start_ready=state==IDLE;
 assign dma_wmask=32'hffffffff;
 wire child_reset=rst_n && state!=IDLE && state!=FAIL;
 wire unpack_start=state==PREP_B || state==PREP_A;
 wire unpack_ready,unpack_in_ready,unpack_valid,unpack_last,unpack_error,unpack_busy,unpack_done,unpack_status;
 wire [263:0] unpack_data;
 wire b_ready,a_ready;
 wire unpack_out_ready=state==READ_B?b_ready:state==READ_A?a_ready:1'b0;
 assign dma_rsp_ready=state==FAIL?1'b1:reading?unpack_in_ready:1'b1;
 kwt_mx36_unpack unpack(.clk(clk),.rst_n(child_reset),.start_valid(unpack_start),.start_ready(unpack_ready),
  .start_blocks(state==PREP_B?16'd128:16'd2),.start_skip(5'b0),
  .s_valid(dma_rsp_valid && reading && !dma_rsp_error),.s_ready(unpack_in_ready),.s_data(dma_rsp_data),
  .m_valid(unpack_valid),.m_ready(unpack_out_ready),.m_data(unpack_data),.m_last(unpack_last),.m_error(unpack_error),
  .busy(unpack_busy),.done(unpack_done),.error(unpack_status));
 wire [4:0] matrix_ready,input_done,active;
 wire [15:0] m_valid,m_error;
 reg [15:0] m_ready;
 wire [31:0] m_data[0:15],m_tag[0:15];wire [3:0] reserved[0:15];
 wire [3:0] ops[0:4],versions[0:4];wire [6:0] rows[0:4];wire [7:0] epochs[0:4];
 generate for(genvar g=0;g<5;g=g+1)begin: command_fields
  assign ops[g]=1;assign versions[g]=0;assign rows[g]=0;assign epochs[g]=epoch;
 end endgenerate
 kwt_h16_matrix matrix(.clk(clk),.rst_n(child_reset),.phase_a(1'b1),
`ifdef KWT_V0
  .projection_column_base(6'd0),
`endif
  .cmd_valid(state==COMMAND?5'b1:5'b0),.cmd_ready(matrix_ready),.cmd_op(ops),.cmd_row(rows),
  .cmd_epoch(epochs),.cmd_version(versions),.cmd_slot(5'b0),
  .a_load_valid(state==READ_A && unpack_valid),.a_load_ready(a_ready),.a_load_group(3'b0),
  .a_load_slot(1'b0),.a_load_block({1'b0,a_block}),.a_load_data(unpack_data),
  .b_load_valid(state==READ_B && unpack_valid),.b_load_ready(b_ready),
  .b_load_bank(weight_block[4:1]),.b_load_address(7'd120+{weight_block[6:5],weight_block[0]}),
  .b_load_data(unpack_data),.b_load_shadow(1'b0),
  .m_valid(m_valid),.m_ready(m_ready),.m_data(m_data),.m_tag(m_tag),.m_error(m_error),
  .row_input_done(input_done),.active_groups(active),.reserved(reserved));
 wire [3:0] selected_core=output_column[3:0];
 wire take_result=state==COLLECT && !beat_full && output_column<64 && m_valid[selected_core];
 always @(*)begin
  m_ready=0;
  if(state==COLLECT && !beat_full && output_column<64)m_ready[selected_core]=1;
 end
 function legal(input [31:0] address,input [31:0] bytes);
  reg [32:0] ending;
  begin ending={1'b0,address}+{1'b0,bytes};
   legal=address[4:0]==0 && address>=32'ha0000000 && ending<=33'ha0080000;
  end
 endfunction
 function overlap(input [31:0] a,input [31:0] al,input [31:0] b,input [31:0] bl);
  overlap=({1'b0,a}<{1'b0,b}+bl) && ({1'b0,b}<{1'b0,a}+al);
 endfunction
 always @(posedge clk)begin
  if(!rst_n)begin
   state<=IDLE;done<=0;error<=0;epoch<=0;input_base<=0;output_base<=0;weight_base<=0;
   dma_valid<=0;dma_read<=1;dma_addr<=0;dma_wdata<=0;
   issued<=0;weight_block<=0;inflight<=0;writes_issued<=0;output_column<=0;a_block<=0;beat_full<=0;write_buffer<=0;
  end else begin
   done<=0;
   if(fire)dma_valid<=0;
   case({fire,pop})
    2'b10:inflight<=inflight+1'b1;
    2'b01:inflight<=inflight-1'b1;
    default:;
   endcase
   if(fire && dma_read)issued<=issued+1'b1;
   if(fire && !dma_read)writes_issued<=writes_issued+1'b1;
   if(reading && (!dma_valid || fire) && issued+fire<beat_limit && inflight+fire-pop<8 && !stop)begin
    dma_valid<=1;dma_read<=1;dma_addr<=read_base+((issued+fire)<<5);dma_wdata<=0;
   end
   if(state==COLLECT && (!dma_valid || fire) && beat_full && inflight+fire-pop<8 && !stop)begin
    dma_valid<=1;dma_read<=0;dma_addr<=output_base+((writes_issued+fire)<<5);dma_wdata<=write_buffer;beat_full<=0;
   end
   if(state==READ_B && unpack_valid && b_ready)weight_block<=weight_block+1'b1;
   if(state==READ_A && unpack_valid && a_ready)a_block<=a_block+1'b1;
   case(state)
    IDLE:if(start_valid && start_ready)begin
     input_base<=descriptor[95:64];output_base<=descriptor[127:96];weight_base<=descriptor[159:128];
     epoch<=epoch+1'b1;error<=0;issued<=0;weight_block<=0;inflight<=0;writes_issued<=0;output_column<=0;a_block<=0;beat_full<=0;
     if(descriptor[31:0]!=32'h4b575431 || descriptor[63:32]!=2 || descriptor[223:192]!=1 || descriptor[511:224]!=0 ||
        !legal(descriptor[95:64],96) || !legal(descriptor[127:96],256) || !legal(descriptor[159:128],4608))begin
      state<=FAIL;error<=3;
     end else if(overlap(descriptor[127:96],256,descriptor[95:64],96) || overlap(descriptor[127:96],256,descriptor[159:128],4608))begin
      state<=FAIL;error<=4;
     end else state<=PREP_B;
    end
    PREP_B:if(unpack_ready)begin state<=READ_B;issued<=0;end
    READ_B:if(unpack_done)begin state<=PREP_A;issued<=0;end
    PREP_A:if(unpack_ready)begin state<=READ_A;issued<=0;end
    READ_A:if(unpack_done)state<=COMMAND;
    COMMAND:if(matrix_ready[0])state<=COLLECT;
    COLLECT:begin
     if(take_result)begin
      write_buffer[output_column[2:0]*32+:32]<=m_data[selected_core];
      output_column<=output_column+1'b1;
      if(output_column[2:0]==7)beat_full<=1;
      if(m_error[selected_core] || m_tag[selected_core]!=={epoch,4'b0,4'd1,7'b0,1'b0,output_column,1'b0})begin state<=FAIL;error<=6;end
     end
     if(output_column==64 && !beat_full && !dma_valid && inflight==0)begin done<=1;state<=IDLE;end
    end
    FAIL:if(!dma_valid && inflight==0)begin done<=1;state<=IDLE;beat_full<=0;end
    default:;
   endcase
   if(state!=IDLE && (stop || (unpack_valid && unpack_out_ready && unpack_error)))begin
    state<=FAIL;error<=cancel?8:pop && dma_rsp_error?5:7;
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n && inflight>8)$fatal(1,"H16 job credit overflow");
`endif
endmodule
