`ifndef KWT_V1_QUANT_SVH
`define KWT_V1_QUANT_SVH
// The same 128x32 physical payload serves legacy two-slot traffic and four
// explicitly addressed V contexts. Fragment boundaries do not freeze scale.
module kwt_v1_quant_pipe #(parameter NONLAST_READY=0)(
 input clk,rst_n,v_mode,
 input [1:0] v_cmd_context,v_s_context,input [4:0] v_s_index,
 input cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output m_valid,input m_ready,output [7:0] m_data,m_scale,output m_last,output [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag
);
 localparam FREE=0,LOAD=1,FULL=2,DONE=3;
 reg [1:0] state[0:3],error[0:3];
 reg [5:0] length[0:3];reg [31:0] tag[0:3];reg [7:0] scale[0:3];
 reg [30:0] maximum[0:3];reg [4:0] loaded_index[0:3];
 reg [1:0] allocate,retire,normal_load_bank;
 reg loading,favor_read;reg [5:0] issue_index;
 wire [1:0] load_bank=v_mode?v_s_context:normal_load_bank;
 wire [4:0] input_index=loaded_index[load_bank];
 wire input_owner=v_mode?state[load_bank]==LOAD:loading;
 wire [1:0] allocate_context=v_mode?v_cmd_context:allocate;
 wire correct_index=!v_mode || v_s_index==input_index;
 `include "fp32_quant_functions.svh"

 function automatic [15:0] compact_fp32(input [31:0] word);
  integer exponent;
  reg [23:0] mantissa;
  begin
   exponent={1'b0,word[30:23]};mantissa={exponent!=0,word[22:0]};
   if(word[30:0]!=0 && exponent==0)begin
    exponent=1;
    if(mantissa[23:8]==0)begin mantissa=mantissa<<16;exponent=exponent-16;end
    if(mantissa[23:16]==0)begin mantissa=mantissa<<8;exponent=exponent-8;end
    if(mantissa[23:20]==0)begin mantissa=mantissa<<4;exponent=exponent-4;end
    if(mantissa[23:22]==0)begin mantissa=mantissa<<2;exponent=exponent-2;end
    if(mantissa[23]==0)begin mantissa=mantissa<<1;exponent=exponent-1;end
   end
   compact_fp32={word[31],9'(exponent),mantissa[23:19],(|mantissa[18:0])};
  end
 endfunction
 function automatic [7:0] compact_element_byte(input [15:0] word,input [7:0] shared_scale);
  integer exponent,unbiased,shift,rounded,remainder,half,code;
  reg [23:0] mantissa;
  begin
   exponent=int'($signed(word[14:6]));
   mantissa={word[5:1],18'b0,word[0]};
   code=0;rounded=0;remainder=0;half=0;shift=0;unbiased=0;
   if(word[5:0]!=0)begin
    unbiased=exponent-{1'b0,shared_scale};
    if(unbiased>=-6)begin
     rounded=mantissa>>20;remainder=mantissa[19:0];
     if(remainder>20'h80000 || (remainder==20'h80000 && rounded[0]))rounded=rounded+1;
     if(rounded==16)begin rounded=8;unbiased=unbiased+1;end
     code=(unbiased+7)*8+rounded-8;
    end else begin
     shift=14-unbiased;
     if(shift<=24)begin
      rounded=mantissa>>shift;remainder=mantissa-(rounded<<shift);half=1<<(shift-1);
      if(remainder>half || (remainder==half && rounded[0]))rounded=rounded+1;
      code=rounded;
     end
    end
   end
   compact_element_byte=code==0?8'h80:{word[15],code[6:0]};
  end
 endfunction

 reg [1:0] used,complete;reg head,tail,pending,pending_slot;
 reg [15:0] result[0:1];reg [4:0] result_index[0:1];
 wire output_valid=used!=0 && complete[head];
 wire [4:0] output_index=result_index[head];
 wire pop=m_valid && m_ready;
 wire want_read=rst_n && state[retire]==FULL && issue_index<length[retire] &&
  (used<2 || (NONLAST_READY && m_valid && !m_last));
 wire need_read=want_read;
 wire want_write=rst_n && input_owner && s_valid;
 wire conflict=need_read && want_write && retire[0]==load_bank[0];
 wire issue=want_read && (!conflict || favor_read);
 wire ram_read=issue;
 wire input_good=rst_n && s_valid && s_ready && correct_index && s_last==(input_index==length[load_bank]-1) && s_data[30:23]!=255;
 wire [30:0] next_max=s_data[30:0]>maximum[load_bank]?s_data[30:0]:maximum[load_bank];
 wire [15:0] ram_data,bank_data[0:1];
 assign ram_data=bank_data[retire[0]];
 generate for(genvar cb=0;cb<2;cb=cb+1)begin: compact_banks
  // Four V contexts retain their original capacity. Context parity selects
  // one of the SAME two physical SP128x16 macros; conflicts remain arbitrated.
  pipeline_sram_1r1w #(.WIDTH(16),.DEPTH(64),.ADDR_W(6),.DUAL_PORT(0)) payload(
   .clk(clk),.read_en(ram_read && retire[0]==1'(cb)),.read_address({retire[1],issue_index[4:0]}),.read_data(bank_data[cb]),
   .write_en(input_good && load_bank[0]==1'(cb)),.write_address({load_bank[1],input_index}),
   .write_data(compact_fp32(s_data)),.write_mask(16'hffff));
 end endgenerate
 assign cmd_ready=state[allocate_context]==FREE && (v_mode?v_cmd_context==allocate:!loading);
 assign s_ready=input_owner && !(need_read && favor_read && retire[0]==load_bank[0]);
 assign m_valid=state[retire]==FULL && output_valid;
 assign m_data=compact_element_byte(result[head],scale[retire]);assign m_scale=scale[retire];
 assign m_last=output_index==length[retire]-1;assign m_tag=tag[retire];
 assign status_valid=state[retire]==DONE;assign status_code=error[retire];assign status_tag=tag[retire];
 always @(posedge clk)begin
  if(!rst_n)begin
   for(integer c=0;c<4;c=c+1)begin state[c]<=FREE;loaded_index[c]<=0;maximum[c]<=0;end
   allocate<=0;retire<=0;loading<=0;normal_load_bank<=0;issue_index<=0;favor_read<=0;
   used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;
  end else begin
   if(conflict)favor_read<=!favor_read;
   case({issue,pop})2'b10:used<=used+1'b1;2'b01:used<=used-1'b1;default:;endcase
   if(pop)begin complete[head]<=0;head<=!head;end
   if(issue)begin result_index[tail]<=issue_index[4:0];tail<=!tail;issue_index<=issue_index+1'b1;complete[tail]<=0;end
   pending<=ram_read;if(ram_read)pending_slot<=tail;
   if(pending)begin result[pending_slot]<=ram_data;complete[pending_slot]<=1;end
   if(cmd_valid && cmd_ready)begin
    tag[allocate_context]<=cmd_tag;length[allocate_context]<=cmd_length;error[allocate_context]<=0;scale[allocate_context]<=127;
    loaded_index[allocate_context]<=0;maximum[allocate_context]<=0;
    allocate<=v_mode?allocate+2'd1:{1'b0,!allocate[0]};
    if(cmd_length==0 || cmd_length>32)begin error[allocate_context]<=3;state[allocate_context]<=DONE;end
    else begin
     state[allocate_context]<=LOAD;
     if(!v_mode)begin loading<=1;normal_load_bank<=allocate_context;end
    end
   end
   if(s_valid && s_ready)begin
    if(!correct_index)begin error[load_bank]<=3;state[load_bank]<=DONE;if(!v_mode)loading<=0;end
    else if(s_last!=(input_index==length[load_bank]-1))begin error[load_bank]<=1;state[load_bank]<=DONE;if(!v_mode)loading<=0;end
    else if(s_data[30:23]==255)begin error[load_bank]<=2;state[load_bank]<=DONE;if(!v_mode)loading<=0;end
    else begin
     maximum[load_bank]<=next_max;
     if(input_index==length[load_bank]-1)begin
      scale[load_bank]<=block_scale(next_max);state[load_bank]<=FULL;if(!v_mode)loading<=0;
     end else loaded_index[load_bank]<=input_index+1'b1;
    end
   end
   if(pop && m_last)state[retire]<=DONE;
   if(status_valid && status_ready)begin state[retire]<=FREE;retire<=v_mode?retire+2'd1:{1'b0,!retire[0]};issue_index<=0;end
  end
 end
`ifndef SYNTHESIS
 reg previous_mode;
 always @(posedge clk)begin
  if(!rst_n)previous_mode<=v_mode;
  else begin
   if(previous_mode!=v_mode)begin
    for(integer c=0;c<4;c=c+1)if(state[c]!=FREE)$fatal(1,"V1 quant mode changed with a live owner");
    if(used!=0 || pending || loading || allocate!=0 || retire!=0 || issue_index!=0)$fatal(1,"V1 quant mode changed without empty reset cursors");
   end
   previous_mode<=v_mode;
   if(used>2)$fatal(1,"V1 quant return credit overflow");
   if(status_valid && (used!=0 || pending))$fatal(1,"V1 quant context released with pending reads");
   if(ram_read && input_good && retire[0]==load_bank[0])$fatal(1,"V1 compact same-bank SP collision");
   if(NONLAST_READY && m_valid && !m_last && !m_ready)$fatal(1,"V1 nonlast ready contract violated");
   if(!v_mode && (allocate[1] || retire[1] || normal_load_bank[1]))$fatal(1,"V1 legacy mode escaped its two slots");
  end
 end
`endif
endmodule

module kwt_v1_quant_block(
 input clk,rst_n,v_mode,input [1:0] v_cmd_context,v_s_context,input [4:0] v_s_index,
 input cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag
);
 wire q_valid,q_ready,q_last,q_status_valid,q_status_ready;wire [7:0] q_data,q_scale;wire [31:0] q_tag;
 reg [4:0] index;reg [255:0] partial,next_partial;
 assign q_ready=!q_last || !m_valid || m_ready;
 // In V mode the full packet must leave the wrapper before its context is
 // reusable. Legacy mode retains the accepted original channel timing.
 assign status_valid=q_status_valid && (!v_mode || !m_valid);
 assign q_status_ready=status_ready && (!v_mode || !m_valid);
 always @(*)begin next_partial=index==0?{32{8'h80}}:partial;next_partial[index*8+:8]=q_data;end
 kwt_v1_quant_pipe #(.NONLAST_READY(1)) quant(.clk(clk),.rst_n(rst_n),.v_mode(v_mode),.v_cmd_context(v_cmd_context),.v_s_context(v_s_context),.v_s_index(v_s_index),
  .cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_length(cmd_length),.cmd_tag(cmd_tag),.s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_last(s_last),
  .m_valid(q_valid),.m_ready(q_ready),.m_data(q_data),.m_scale(q_scale),.m_last(q_last),.m_tag(q_tag),
  .status_valid(q_status_valid),.status_ready(q_status_ready),.status_code(status_code),.status_tag(status_tag));
 always @(posedge clk)begin
  if(!rst_n)begin m_valid<=0;index<=0;partial<={32{8'h80}};m_data<=0;m_tag<=0;end
  else begin
   if(m_valid && m_ready)m_valid<=0;
   if(q_valid && q_ready)begin
    partial<=next_partial;
    if(q_last)begin m_valid<=1;m_data<={q_scale,next_partial};m_tag<=q_tag;index<=0;end
    else index<=index+1'b1;
   end
  end
 end
endmodule
`endif
