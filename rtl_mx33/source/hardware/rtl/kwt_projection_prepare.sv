`include "kwt_quant_links.svh"
// Q/K/V preparation client. The global layer owns the DMA frontend, matrix
// banks/cores and four quantizers; this client borrows two quantization lanes.
module kwt_projection_prepare(input [127:0] quad_hold_data,output quad_hold_write,output [127:0] quad_hold_wdata,output [6:0] retired_XQ_rows,
 input quant_fork_valid,quant_fork_commit,input [7:0] quant_fork_index,input [263:0] quant_fork_data,output quant_fork_waiting,
input backend_hold_write,input [263:0] backend_hold_wdata,output [263:0] backend_hold_data,

 input [7:0] resident_blocks_ready,output resident_read_valid,input resident_read_ready,
 output [6:0] resident_read_row,output resident_read_block,input [263:0] resident_read_data,

`ifdef KWT_V1
 output [1:0] v_cmd_context[0:1],v_s_context[0:1],output [4:0] v_s_index[0:1],
`endif
`ifdef KWT_V0
 output [5:0] matrix_cmd_column_base,
`endif
 input vy_owner,vy_read_en,vy_write_en,
 input [9:0] vy_read_address,vy_write_address,input [31:0] vy_write_data,
 output [31:0] vy_read_data,

`include "kwt_shared_quant_ports.svh"
 output cache_take,input cache_ready,input cache_valid,output cache_pop,
 input [263:0] cache_data,input cache_last,
 input clk,rst_n,start_valid,output start_ready,input [31:0] start_input,start_weights,start_output,
 input [3:0] start_op,input [15:0] start_tag,input cancel,
 output busy,output reg done,output reg [7:0] error,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input r_rsp_valid,output r_rsp_ready,input [255:0] r_rsp_data,input [15:0] r_rsp_tag,input r_rsp_error,
 output w_valid,input w_ready,output [31:0] w_addr,output [255:0] w_data,output [31:0] w_mask,output [15:0] w_tag,
 input w_rsp_valid,output w_rsp_ready,input [15:0] w_rsp_tag,input w_rsp_error,input frontend_idle,output stop_new,
 output matrix_reset_n,
 output matrix_cmd_valid,input matrix_cmd_ready,output [3:0] matrix_cmd_op,output [6:0] matrix_cmd_row,
 output [7:0] matrix_cmd_epoch,output [3:0] matrix_cmd_version,output matrix_cmd_slot,input matrix_input_done,
 output a_valid,input a_ready,output a_slot,output [2:0] a_block,output [263:0] a_data,
 output b_valid,input b_ready,output [3:0] b_bank,output [6:0] b_address,output [263:0] b_data,output b_shadow,
 input [15:0] matrix_valid,output [15:0] matrix_ready,input [31:0] matrix_data[0:15],matrix_tag[0:15],input [15:0] matrix_error,
 output [31:0] compute_cycles,output [3:0] phase
);
`include "kwt_dedicated_bank_map.svh"

 localparam IDLE=0,WEIGHT_START=1,WEIGHT_LOAD=2,CLIENT_START=3,RUN=4,FAIL=5;
 reg [2:0] state;
 reg [31:0] input_base,weights_base,output_base,cycles;
 reg [15:0] tag;reg [3:0] op;
 reg [7:0] weight_issue,weight_receive,weight_block,output_block,write_issued,write_acked;
 reg [8:0] v_blocks;
 reg weights_done,source_finished,sink_finished,pack_finished,favor_v1;
 assign busy=state!=IDLE;assign start_ready=state==IDLE;assign phase={1'b0,state};assign compute_cycles=cycles;
 assign matrix_reset_n=rst_n && busy && state!=FAIL && !cancel;
 wire selected=output_block[0];
 `KWT_Q_DECLARE(raw)
 `KWT_Q_DECLARE(v)
 wire use_v=op==3;
 assign shared_reset_n=use_v?v_reset_n:raw_reset_n;
 assign shared_status_ready=use_v?v_status_ready:raw_status_ready;
 assign raw_cmd_ready=use_v?0:shared_cmd_ready;assign v_cmd_ready=use_v?shared_cmd_ready:0;
 assign raw_s_ready=use_v?0:shared_s_ready;assign v_s_ready=use_v?shared_s_ready:0;
 assign raw_m_valid=use_v?0:shared_m_valid;assign v_m_valid=use_v?shared_m_valid:0;
 assign raw_status_valid=use_v?0:shared_status_valid;assign v_status_valid=use_v?shared_status_valid:0;
 assign shared_cmd_valid=use_v?v_cmd_valid:raw_cmd_valid;
 assign shared_s_valid=use_v?v_s_valid:raw_s_valid;assign shared_s_last=use_v?v_s_last:raw_s_last;
 assign shared_m_ready=use_v?v_m_ready:raw_m_ready;
 generate for(genvar l=0;l<2;l=l+1)begin: quant_routing
  assign shared_cmd_length[l]=use_v?v_cmd_length[l]:raw_cmd_length[l];
  assign shared_cmd_tag[l]=use_v?v_cmd_tag[l]:raw_cmd_tag[l];
  assign shared_s_data[l]=use_v?v_s_data[l]:raw_s_data[l];
  assign shared_s_data_hi[l]=use_v?32'b0:raw_s_data_hi[l];
  assign raw_m_data[l]=shared_m_data[l];assign v_m_data[l]=shared_m_data[l];
  assign raw_m_tag[l]=shared_m_tag[l];assign v_m_tag[l]=shared_m_tag[l];
  assign raw_status_code[l]=shared_status_code[l];assign v_status_code[l]=shared_status_code[l];
  assign raw_status_tag[l]=shared_status_tag[l];assign v_status_tag[l]=shared_status_tag[l];
 end endgenerate
 wire unpack_start_ready,unpack_ready,unpack_valid,unpack_last,unpack_error,unpack_busy,unpack_done,unpack_status;
 wire [263:0] unpack_data;
 assign cache_take=state==WEIGHT_START;
 assign unpack_start_ready=cache_ready;
 assign unpack_valid=state==WEIGHT_LOAD && cache_valid;
 assign unpack_data=cache_data;
 assign cache_pop=state==WEIGHT_LOAD && b_ready;
 assign unpack_done=unpack_valid && b_ready && cache_last;
 assign unpack_error=0;assign unpack_status=0;
 wire source_ready,source_busy,source_done;wire [7:0] source_error;
 wire source_rvalid,source_rready,source_rrspready;wire [31:0] source_raddr;wire [15:0] source_rtag;
 wire [31:0] source_extra[0:1],raw_quad_data[0:3];
 assign raw_quad_data[0]=source_odata[0];assign raw_quad_data[1]=source_odata[1];
 assign raw_quad_data[2]=source_extra[0];assign raw_quad_data[3]=source_extra[1];
 wire source_ovalid,source_oready;wire [31:0] source_odata[0:1];wire [6:0] source_orow;wire [5:0] source_ocolumn[0:1];
 wire raw_ready,raw_busy,raw_done,v_ready,v_busy,v_done;wire [7:0] raw_error;wire [1:0] v_error;
 wire client_start=state==CLIENT_START && source_ready && (use_v?v_ready:raw_ready);
 wire abort=cancel || state==FAIL;
 kwt_project_rows source(.o_data_extra(source_extra),.retired_XQ_rows(retired_XQ_rows),.quant_fork_valid(quant_fork_valid),.quant_fork_commit(quant_fork_commit),.quant_fork_index(quant_fork_index),.quant_fork_data(quant_fork_data),.quant_fork_waiting(quant_fork_waiting),
.backend_hold_write(backend_hold_write),.backend_hold_wdata(backend_hold_wdata),.backend_hold_data(backend_hold_data),

 .resident_blocks_ready(resident_blocks_ready),.resident_read_valid(resident_read_valid),.resident_read_ready(resident_read_ready),
 .resident_read_row(resident_read_row),.resident_read_block(resident_read_block),.resident_read_data(resident_read_data),

`ifdef KWT_V0
 .matrix_cmd_column_base(matrix_cmd_column_base),
`endif
 .clk(clk),.rst_n(rst_n),.start_valid(client_start),.start_ready(source_ready),
  .start_input(input_base),.start_op(op),.start_tag(tag),.cancel(abort),.busy(source_busy),.done(source_done),.error(source_error),
  .r_valid(source_rvalid),.r_ready(source_rready),.r_addr(source_raddr),.r_tag(source_rtag),
  .r_rsp_valid(state==RUN && r_rsp_valid),.r_rsp_ready(source_rrspready),.r_rsp_data(r_rsp_data),.r_rsp_tag(r_rsp_tag),.r_rsp_error(r_rsp_error),
  .matrix_cmd_valid(matrix_cmd_valid),.matrix_cmd_ready(matrix_cmd_ready),.matrix_cmd_op(matrix_cmd_op),.matrix_cmd_row(matrix_cmd_row),
  .matrix_cmd_epoch(matrix_cmd_epoch),.matrix_cmd_version(matrix_cmd_version),.matrix_cmd_slot(matrix_cmd_slot),.matrix_input_done(matrix_input_done),
  .a_valid(a_valid),.a_ready(a_ready),.a_slot(a_slot),.a_block(a_block),.a_data(a_data),
  .matrix_valid(matrix_valid),.matrix_ready(matrix_ready),.matrix_data(matrix_data),.matrix_tag(matrix_tag),.matrix_error(matrix_error),
  .o_valid(source_ovalid),.o_ready(source_oready),.o_data(source_odata),.o_row(source_orow),.o_column(source_ocolumn));
 wire raw_pready;wire [1:0] raw_packet_valid,v_packet_valid,v_input_ready;
 wire [6:0] v_rows[0:1];
 assign v_rows[0]=source_orow;assign v_rows[1]=source_orow;
 reg [1:0] raw_packet_ready,v_packet_ready;
`ifdef KWT_V1
 reg [1:0] v_pair_accepted;
 wire [1:0] v_pair_valid={2{source_ovalid && use_v}} & ~v_pair_accepted;
 always @(posedge clk)begin
  if(!rst_n || state!=RUN || !use_v || cancel)v_pair_accepted<=0;
  else if(source_ovalid && source_oready)v_pair_accepted<=0;
  else v_pair_accepted<=v_pair_accepted | (v_pair_valid & v_input_ready);
 end
`endif
 wire [263:0] raw_packet_data[0:1],v_packet_data[0:1];wire [31:0] raw_packet_tag[0:1],v_packet_tag[0:1];
 kwt_projection_quad_quant raw_sink(.pair_data_hi(),.reused_pair_data(quad_hold_data),.reused_pair_write(quad_hold_write),.reused_pair_wdata(quad_hold_wdata),`KWT_Q_CONNECT(raw)
  .clk(clk),.rst_n(rst_n),.start_valid(client_start && !use_v),.start_ready(raw_ready),.start_tag(tag),.start_op(op),.cancel(abort),
  .p_valid(source_ovalid && !use_v),.p_ready(raw_pready),.p_row(source_orow),.p_data(raw_quad_data),
  .m_valid(raw_packet_valid),.m_ready(raw_packet_ready),.m_data(raw_packet_data),.m_tag(raw_packet_tag),.busy(raw_busy),.done(raw_done),.error(raw_error));
 kwt_v_transpose v_sink(
`ifdef KWT_V1
 .v_cmd_context(v_cmd_context),.v_s_context(v_s_context),.v_s_index(v_s_index),
`endif
 .vy_owner(vy_owner),.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),`KWT_Q_CONNECT(v)
  .clk(clk),.rst_n(rst_n),.start_valid(client_start && use_v),.start_ready(v_ready),.start_tag(tag),.cancel(abort),
`ifdef KWT_V1
  .s_valid(v_pair_valid),.s_ready(v_input_ready),
`else
  .s_valid({source_ovalid && use_v && v_input_ready[0],source_ovalid && use_v && v_input_ready[1]}),.s_ready(v_input_ready),
`endif
  .s_data(source_odata),.s_row(v_rows),.s_column(source_ocolumn),
  .m_valid(v_packet_valid),.m_ready(v_packet_ready),.m_data(v_packet_data),.m_tag(v_packet_tag),.busy(v_busy),.done(v_done),.error(v_error));
`ifdef KWT_V1
 assign source_oready=use_v?(&(v_pair_accepted | v_input_ready)):raw_pready;
`else
 assign source_oready=use_v?(&v_input_ready):raw_pready;
`endif
 wire pack_ready,pack_valid,pack_last,pack_busy,pack_done,pack_error;
 wire [255:0] pack_data;wire [31:0] pack_mask;
 wire output_bad=state==RUN && !use_v && output_block<198 && raw_packet_valid[selected] && raw_packet_tag[selected]!={tag,4'h2,op,output_block};
 wire v_select=v_packet_valid[1] && (!v_packet_valid[0] || favor_v1);
 wire v_bad=state==RUN && use_v && ((v_packet_valid[0] && (v_packet_tag[0][31:16]!=tag || v_packet_tag[0][8]!=0)) ||
                                  (v_packet_valid[1] && (v_packet_tag[1][31:16]!=tag || v_packet_tag[1][8]!=1)));
 // Q is written once to its final resident bank; shared Q packer is removed.
 assign pack_ready=0;assign pack_valid=0;assign pack_data=0;assign pack_mask=0;
 assign pack_last=0;assign pack_busy=0;assign pack_done=0;assign pack_error=0;
 assign r_valid=state==RUN?source_rvalid:1'b0;
 assign r_addr=state==WEIGHT_LOAD?weights_base+(32'(weight_issue)<<5):source_raddr;
 assign r_tag=state==WEIGHT_LOAD?(16'hf000|{8'b0,weight_issue}):source_rtag;
 assign source_rready=state==RUN && r_ready;
 assign r_rsp_ready=state==FAIL || r_rsp_error?1'b1:source_rrspready;
 assign w_valid=0;
 assign w_addr=output_base+(32'(write_issued)<<5);assign w_data=pack_data;assign w_mask=pack_mask;
 assign w_tag={8'h51,write_issued};assign w_rsp_ready=1'b1;
 wire raw_to_bank=state==RUN && (op==1 || op==2) && output_block<198 && raw_packet_valid[selected] && !output_bad;
 wire v_to_bank=state==RUN && op==3 && (|v_packet_valid) && !v_bad;
 assign b_valid=state==WEIGHT_LOAD?unpack_valid:raw_to_bank || v_to_bank;
 assign b_data=state==WEIGHT_LOAD?unpack_data:use_v?v_packet_data[v_select]:raw_packet_data[selected];
 assign b_bank=state==WEIGHT_LOAD?{1'b0,weight_block[3:1]}:use_v?{1'b0,v_packet_tag[v_select][10:8]}:{1'b0,(op==1?dm_q_bank(raw_packet_tag[selected][7:0]):dm_k_bank(raw_packet_tag[selected][7:0]))};
 assign b_address=state==WEIGHT_LOAD?7'd80+{weight_block[6:4],weight_block[0]}:
                  use_v?7'd80+{v_packet_tag[v_select][13:11],v_packet_tag[v_select][15:14]}:op==1?dm_q_addr(raw_packet_tag[selected][7:0]):dm_k_addr(raw_packet_tag[selected][7:0]);
 assign b_shadow=1'b0;
 always @(*)begin
  raw_packet_ready=0;v_packet_ready=0;
  
  if(raw_to_bank)raw_packet_ready[selected]=b_ready;
  if(v_to_bank)v_packet_ready[v_select]=b_ready;
 end
 wire bus_bad=(r_rsp_valid && r_rsp_error) || (w_rsp_valid && w_rsp_error);
 wire weight_bad=state==WEIGHT_LOAD && unpack_valid && b_ready && unpack_error;
 wire client_bad=state==RUN && (source_error!=0 || (use_v?v_error!=0:raw_error!=0));
 assign stop_new=abort || bus_bad || weight_bad || output_bad || v_bad || client_bad;
 function legal(input [31:0] address,input [31:0] bytes);
  legal=address[4:0]==0 && address>=32'ha0000000 && {1'b0,address}+{1'b0,bytes}<=33'ha0080000;
 endfunction
 function overlap(input [31:0] a,input [31:0] al,input [31:0] b,input [31:0] bl);
  overlap=({1'b0,a}<{1'b0,b}+bl) && ({1'b0,b}<{1'b0,a}+al);
 endfunction
 always @(posedge clk)begin
  if(!rst_n)begin
   state<=IDLE;done<=0;error<=0;input_base<=0;weights_base<=0;output_base<=0;tag<=0;op<=0;cycles<=0;
   weight_issue<=0;weight_receive<=0;weight_block<=0;output_block<=0;write_issued<=0;write_acked<=0;v_blocks<=0;
   weights_done<=0;source_finished<=0;sink_finished<=0;pack_finished<=0;favor_v1<=0;
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    input_base<=start_input;weights_base<=start_weights;output_base<=start_output;tag<=start_tag;op<=start_op;cycles<=0;error<=0;
    weight_issue<=0;weight_receive<=0;weight_block<=0;output_block<=0;write_issued<=0;write_acked<=0;v_blocks<=0;
    weights_done<=0;source_finished<=0;sink_finished<=0;pack_finished<=0;favor_v1<=0;
    if(start_op<1 || start_op>3 || !legal(start_input,7136) || !legal(start_weights,4224) || (start_op==1 && !legal(start_output,7128)))begin state<=FAIL;error<=3;end
    else if(start_op==1 && (overlap(start_output,7128,start_input,7136) || overlap(start_output,7128,start_weights,4224)))begin state<=FAIL;error<=4;end
    else state<=WEIGHT_START;
   end else if(busy)begin
    if(state==RUN)cycles<=cycles+1'b1;
    if(state==WEIGHT_START && unpack_start_ready)state<=CLIENT_START;
    if(state==WEIGHT_LOAD)begin
     if(r_valid && r_ready)weight_issue<=weight_issue+1'b1;
     if(r_rsp_valid && r_rsp_ready)weight_receive<=weight_receive+1'b1;
     if(unpack_valid && b_ready)weight_block<=weight_block+1'b1;
     if(unpack_done)weights_done<=1;
     if((weights_done || unpack_done) && frontend_idle)state<=CLIENT_START;
    end
    if(client_start)state<=RUN;
    if(state==RUN)begin
     if(source_done)source_finished<=1;
     if(use_v?v_done:raw_done)sink_finished<=1;
     if(pack_done)pack_finished<=1;
     if((raw_packet_valid[0] && raw_packet_ready[0]) || (raw_packet_valid[1] && raw_packet_ready[1]))output_block<=output_block+1'b1;
     if((v_packet_valid[0] && v_packet_ready[0]) || (v_packet_valid[1] && v_packet_ready[1]))begin v_blocks<=v_blocks+1'b1;favor_v1<=!v_select;end
     if(w_valid && w_ready)write_issued<=write_issued+1'b1;
     if(w_rsp_valid)write_acked<=write_acked+1'b1;
     if(source_finished && sink_finished && frontend_idle &&
        (!use_v?output_block==198:v_blocks==256))begin state<=IDLE;done<=1;end
    end
    if(state==FAIL && frontend_idle)begin state<=IDLE;done<=1;end
    if(state!=FAIL && (stop_new || (w_rsp_valid && w_rsp_tag!={8'h51,write_acked})))begin
     state<=FAIL;error<=cancel?8:bus_bad?5:source_error!=0?source_error:raw_error!=0 && !use_v?raw_error:weight_bad?7:6;
    end
   end
  end
 end
endmodule
