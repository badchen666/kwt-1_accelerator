// One shared adder performs bias and residual as two distinct rounded adds.
// Reserved feedback entries replace a complete raw/bias row SRAM.
// Residual payload stays in the external single-port X/H ring until consumed.
module kwt_residual_ln # (parameter OP=6,FEEDBACK_DEPTH=8,FAW=$clog2(FEEDBACK_DEPTH))(
 input norm_ready,
 input clk,rst_n,enable,input [7:0] epoch,input [3:0] version,
 input bias_valid,output bias_ready,input [5:0] bias_index,input [31:0] bias_data,
 input p_valid,output p_ready,input [6:0] p_index,input [31:0] p_data,input p_last,
 input s_valid,output s_ready,input [31:0] s_data,input [6:0] s_row,input [5:0] s_column,input s_error,
 output r_valid,input r_ready,output [3:0] r_slot,output [31:0] r_tag,
 input r_m_valid,output r_m_ready,input [31:0] r_m_data,r_m_tag,input r_m_last,
 output m_valid,input m_ready,output [31:0] m_data,m_tag,output [5:0] m_column,output m_last,
 output reg error,output [15:0] bias_adds,residual_adds
);
 assign bias_ready=!enable;
 reg [1:0] input_used,input_complete;
 reg input_head,input_tail,bias_pending,bias_pending_slot;
 reg [31:0] input_data[0:1],input_bias[0:1],input_tags[0:1];
 wire [31:0] bias_q;
 wire input_valid=input_used!=0 && input_complete[input_head];
 wire input_pop;
 assign s_ready=enable && !error && (input_used<2 || input_pop);
 wire input_push=s_valid && s_ready;
 pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(64),.DUAL_PORT(0)) biases(
  .clk(clk),.read_en(input_push),.read_address(s_column),.read_data(bias_q),
  .write_en(rst_n && bias_valid && bias_ready),.write_address(bias_index),.write_data(bias_data),.write_mask(32'hffffffff));
 reg [31:0] feedback_data[0:FEEDBACK_DEPTH-1];
 reg [FAW-1:0] feedback_head,feedback_tail;
 reg [FAW:0] feedback_used,reserved;
 reg [15:0] first_issued,second_issued,residual_requested;
 reg [6:0] read_row,input_row,ln_command_row,ln_active_row;
 reg [5:0] read_column,input_column,output_column;
 reg ln_feeding;
 // First-pass results are ordered. Their oldest tag follows directly from
 // the number of accepted residual adds; no per-entry tag payload is needed.
 wire [31:0] feedback_head_tag={epoch,version,4'(OP),second_issued[12:6],2'b0,second_issued[5:0],1'b0};
 wire feedback_valid=feedback_used!=0;
 assign r_valid=enable && !error && residual_requested<first_issued;
 assign r_slot=read_row[3:0];assign r_tag={epoch,version,4'h0,read_row,9'b0};
 assign bias_adds=first_issued;assign residual_adds=second_issued;
 wire ln_cmd_ready,ln_s_ready,ln_status,lp_status,lp_set;
 wire [2:0] ln_code,ln_source,lp_code;wire [31:0] ln_status_tag;
 wire ln_command=enable && norm_ready && !error && !ln_feeding && feedback_valid &&
                 feedback_head_tag[15:9]==ln_command_row && ln_command_row<99;
 wire adder_ready,adder_valid,adder_last,adder_output_ready;
 wire [31:0] adder_data,adder_tag;wire [1:0] adder_error;
 wire choose_residual=feedback_valid && r_m_valid && ln_feeding &&
                      feedback_head_tag[15:9]==ln_active_row;
 wire choose_bias=!choose_residual && input_valid && reserved<FEEDBACK_DEPTH;
 wire adder_input_valid=enable && !error && (choose_residual || choose_bias);
 wire [31:0] adder_a=choose_residual?feedback_data[feedback_head]:input_data[input_head];
 wire [31:0] adder_b=choose_residual?r_m_data:input_bias[input_head];
 wire [31:0] adder_input_tag=choose_residual?(feedback_head_tag|32'b1):input_tags[input_head];
 wire first_accept=adder_input_valid && adder_ready && choose_bias;
 wire second_accept=adder_input_valid && adder_ready && choose_residual;
 assign input_pop=first_accept;assign r_m_ready=second_accept;
 wire first_return=adder_valid && adder_output_ready && !adder_tag[0];
 assign adder_output_ready=adder_tag[0]?ln_s_ready:feedback_used<FEEDBACK_DEPTH;
 fp32_add_pipe adder(.clk(clk),.rst_n(rst_n && enable && !error),
  .s_valid(adder_input_valid),.s_ready(adder_ready),.s_a(adder_a),.s_b(adder_b),.s_tag(adder_input_tag),.s_last(adder_input_tag[8:1]==63),
  .m_valid(adder_valid),.m_ready(adder_output_ready),.m_data(adder_data),.m_tag(adder_tag),.m_last(adder_last),.m_error(adder_error));
 ln64_pipe_sram norm(.clk(clk),.rst_n(rst_n && !error),
  .p_valid(p_valid),.p_ready(p_ready),.p_set(1'b0),.p_version({28'b0,version}),.p_index(p_index),.p_data(p_data),.p_last(p_last),
  .p_status_valid(lp_status),.p_status_ready(1'b1),.p_status_code(lp_code),.p_status_set(lp_set),
  .cmd_valid(ln_command),.cmd_ready(ln_cmd_ready),.cmd_tag({epoch,version,4'(OP),ln_command_row,9'b0}),.cmd_set(1'b0),.cmd_version({28'b0,version}),
  .s_valid(adder_valid && adder_tag[0]),.s_ready(ln_s_ready),.s_data(adder_data),.s_last(adder_last),
  .m_valid(m_valid),.m_ready(m_ready),.m_data(m_data),.m_tag(m_tag),.m_last(m_last),
  .status_valid(ln_status),.status_ready(1'b1),.status_tag(ln_status_tag),.status_code(ln_code),.status_source(ln_source));
 assign m_column=output_column;
 always @(posedge clk)begin
  if(!rst_n)error<=0;
  else if((input_push && (s_error || s_row!=input_row || s_column!=input_column)) ||
          (adder_valid && adder_error!=0) || (lp_status && lp_code!=0) || (ln_status && ln_code!=0) ||
          (second_accept && (r_m_tag!={epoch,version,4'h0,feedback_head_tag[15:9],9'b0} ||
                             r_m_last!=(feedback_head_tag[8:1]==63))))error<=1;
  if(!rst_n || !enable)begin
   input_used<=0;input_complete<=0;input_head<=0;input_tail<=0;bias_pending<=0;bias_pending_slot<=0;
   feedback_head<=0;feedback_tail<=0;feedback_used<=0;reserved<=0;
   first_issued<=0;second_issued<=0;residual_requested<=0;read_row<=0;read_column<=0;input_row<=0;input_column<=0;
   ln_feeding<=0;ln_command_row<=0;ln_active_row<=0;output_column<=0;
  end else begin
   case({input_push,input_pop})
    2'b10:input_used<=input_used+1'b1;
    2'b01:input_used<=input_used-1'b1;
    default:;
   endcase
   if(input_pop)begin input_complete[input_head]<=0;input_head<=!input_head;end
   if(input_push)begin
    input_data[input_tail]<=s_data;input_tags[input_tail]<={epoch,version,4'(OP),s_row,2'b0,s_column,1'b0};
    input_complete[input_tail]<=0;bias_pending_slot<=input_tail;input_tail<=!input_tail;
    if(s_column==63)begin input_column<=0;input_row<=input_row+1'b1;end else input_column<=input_column+1'b1;
   end
   bias_pending<=input_push;
   if(bias_pending)begin input_bias[bias_pending_slot]<=bias_q;input_complete[bias_pending_slot]<=1;end
   case({first_accept,second_accept})
    2'b10:reserved<=reserved+1'b1;
    2'b01:reserved<=reserved-1'b1;
    default:;
   endcase
   case({first_return,second_accept})
    2'b10:feedback_used<=feedback_used+1'b1;
    2'b01:feedback_used<=feedback_used-1'b1;
    default:;
   endcase
   if(first_accept)first_issued<=first_issued+1'b1;
   if(second_accept)begin second_issued<=second_issued+1'b1;feedback_head<=feedback_head+1'b1;end
   if(first_return)begin feedback_data[feedback_tail]<=adder_data;feedback_tail<=feedback_tail+1'b1;end
   if(r_valid && r_ready)begin
    residual_requested<=residual_requested+1'b1;
    if(read_column==63)begin read_column<=0;read_row<=read_row+1'b1;end else read_column<=read_column+1'b1;
   end
   if(ln_command && ln_cmd_ready)begin ln_feeding<=1;ln_active_row<=ln_command_row;ln_command_row<=ln_command_row+1'b1;end
   if(adder_valid && adder_output_ready && adder_tag[0] && adder_last)ln_feeding<=0;
   if(m_valid && m_ready)begin if(m_last)output_column<=0;else output_column<=output_column+1'b1;end
  end
 end
`ifndef SYNTHESIS
 initial if(FEEDBACK_DEPTH<2 || (1<<FAW)!=FEEDBACK_DEPTH)$fatal(1,"invalid residual feedback depth");
 always @(posedge clk)if(rst_n && enable)begin
  if(input_used>2 || feedback_used>FEEDBACK_DEPTH || reserved>FEEDBACK_DEPTH)$fatal(1,"residual add feedback credit overflow");
  if(second_accept && reserved==0)$fatal(1,"unreserved residual add");
 end
`endif
endmodule
