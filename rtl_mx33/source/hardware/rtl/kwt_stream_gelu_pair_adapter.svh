`ifndef KWT_STREAM_GELU_PAIR_ADAPTER_SVH
`define KWT_STREAM_GELU_PAIR_ADAPTER_SVH
// Same original two-pair128-bit FIFO and global quantizers2/3. A command is
// identified by the frozen 4/8-row tile order; quantization tails may overlap
// the next raw tile. No FP32/quantized payload storage is added.
module kwt_stream_gelu_pair_adapter(
`include "kwt_shared_quant_ports.svh"
 input clk,rst_n,input [7:0] epoch,input [3:0] version,
 input p_valid,output p_ready,input [31:0] p_data[0:1],p_tag[0:1],input [1:0] p_last,
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg error,output done,output [15:0] accepted_words
);
 reg [1:0] pair_used;reg pair_head,pair_tail;
 reg [31:0] pair_lo[0:1],pair_hi[0:1];reg pair_lane_mem[0:1],pair_last_mem[0:1];
 wire pair_full=pair_used!=0;
 wire pair_lane=pair_lane_mem[pair_head],pair_last=pair_last_mem[pair_head];
 reg [1:0] command_active;
 reg [6:0] active_row[0:1];reg [2:0] active_block[0:1];
 reg [8:0] outputs[0:1],statuses[0:1];reg [15:0] words;
 function automatic [6:0] sequence_row(input [8:0] count);
  integer n;
  begin
   n=int'(count);
   if(n<32) sequence_row=7'(0+(n/16)*4+n%4);
   else if(n<192) sequence_row=7'(8+((n-32)/32)*8+(n-32)%8);
   else if(n<384) sequence_row=7'(48+((n-192)/64)*16+(n-192)%16);
   else sequence_row=7'(96+((n-384)/12)*3+(n-384)%3);
  end
 endfunction
 function automatic [1:0] sequence_tile(input [8:0] count);
  integer n;
  begin
   n=int'(count);
   if(n<32) sequence_tile=2'((n%16)/4) ^ {2{1'(0+n/16)}};
   else if(n<192) sequence_tile=2'(((n-32)%32)/8) ^ {2{1'(2+(n-32)/32)}};
   else if(n<384) sequence_tile=2'(((n-192)%64)/16) ^ {2{1'(7+(n-192)/64)}};
   else sequence_tile=2'(((n-384)%12)/3) ^ {2{1'(10+(n-384)/12)}};
  end
 endfunction
 function automatic [31:0] result_tag(input [8:0] count,input lane);
  result_tag={epoch,version,4'h8,sequence_row(count),5'b0,sequence_tile(count),lane,1'b0};
 endfunction
 wire [8:0] input_job=words[14:6];
 wire [6:0] write_row=sequence_row(input_job);
 wire [7:0] write_column={sequence_tile(input_job),words[5:0]};
 wire active=rst_n && !error;
 wire [1:0] scalar_fire=shared_s_valid & shared_s_ready;
 wire accept=p_valid && p_ready;
 assign accepted_words=words;assign shared_reset_n=active;assign shared_status_ready=2'b11;
 assign p_ready=active && words<25344 && pair_used<2 && command_active[write_column[5]] &&
  active_row[write_column[5]]==write_row && active_block[write_column[5]]==write_column[7:5];
 assign done=active && words==25344 && !pair_full && command_active==0 &&
  outputs[0]==396 && outputs[1]==396 && statuses[0]==396 && statuses[1]==396;
 generate for(genvar lane=0;lane<2;lane=lane+1)begin: lanes
  localparam LANE_BIT=(lane!=0);
  assign shared_cmd_valid[lane]=active && p_valid && words<25344 && write_column[4:0]==0 && write_column[5]==LANE_BIT && !command_active[lane];
  assign shared_cmd_length[lane]=32;assign shared_cmd_tag[lane]=result_tag(input_job,LANE_BIT);
  assign shared_s_valid[lane]=active && pair_full && pair_lane==LANE_BIT;
  assign shared_s_data[lane]=pair_lo[pair_head];assign shared_s_data_hi[lane]=pair_hi[pair_head];assign shared_s_last[lane]=pair_last;
  assign m_valid[lane]=active && shared_m_valid[lane];assign m_data[lane]=shared_m_data[lane];assign m_tag[lane]=shared_m_tag[lane];
  assign shared_m_ready[lane]=active && m_ready[lane];
  always @(posedge clk)begin
   if(!active)begin command_active[lane]<=0;active_row[lane]<=0;active_block[lane]<=0;outputs[lane]<=0;statuses[lane]<=0;end
   else begin
    if(shared_cmd_valid[lane] && shared_cmd_ready[lane])begin command_active[lane]<=1;active_row[lane]<=write_row;active_block[lane]<=write_column[7:5];end
    if(scalar_fire[lane] && shared_s_last[lane])command_active[lane]<=0;
    if(m_valid[lane] && m_ready[lane])outputs[lane]<=outputs[lane]+1'b1;
    if(shared_status_valid[lane])statuses[lane]<=statuses[lane]+1'b1;
   end
  end
 end endgenerate
 wire bad_input=p_valid && (words>=25344 || p_tag[0]!={epoch,version,4'h7,write_row,write_column,1'b0} ||
  p_tag[1]!=(p_tag[0]|32'd2) || p_last!={2{write_column[5:0]==62}});
 wire bad_result=(m_valid[0] && m_ready[0] && (outputs[0]>=396 || m_tag[0]!=result_tag(outputs[0],0))) ||
  (m_valid[1] && m_ready[1] && (outputs[1]>=396 || m_tag[1]!=result_tag(outputs[1],1)));
 wire bad_status=(shared_status_valid[0] && (statuses[0]>=396 || shared_status_code[0]!=0 || shared_status_tag[0]!=result_tag(statuses[0],0))) ||
  (shared_status_valid[1] && (statuses[1]>=396 || shared_status_code[1]!=0 || shared_status_tag[1]!=result_tag(statuses[1],1)));
 always @(posedge clk)begin
  if(!rst_n)begin error<=0;pair_used<=0;pair_head<=0;pair_tail<=0;words<=0;end
  else if(active)begin
   if(accept)begin
    pair_lane_mem[pair_tail]<=write_column[5];pair_last_mem[pair_tail]<=write_column[4:0]==30;
    pair_lo[pair_tail]<=p_data[0];pair_hi[pair_tail]<=p_data[1];pair_tail<=!pair_tail;words<=words+2;
   end
   case({accept,(|scalar_fire)})2'b10:pair_used<=pair_used+1'b1;2'b01:pair_used<=pair_used-1'b1;default:;endcase
   if(|scalar_fire)pair_head<=!pair_head;
   if(pair_used>2)$fatal(1,"stream G2 original pair FIFO overflow");
   if(bad_input || bad_result || bad_status)error<=1;
  end
 end
endmodule
`endif
