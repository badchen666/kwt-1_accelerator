`timescale 1ns/1ps
// Experimental dual-element quantizer. A 64-bit SP layout has four physical
// RAMSP128X16 macros, even though only 32 logical 64-bit words are addressed.
// All read credits are registered; a current pop cannot grant a current read.
module round5_pair_quant_block(
 input clk,rst_n,cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,input cmd_pair,
 input s_valid,output s_ready,input [31:0] s_data,s_data_hi,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag
);
 localparam FREE=0,LOAD=1,FULL=2,DONE=3;
 reg [1:0] state[0:1],error[0:1];reg [5:0] length[0:1];reg [31:0] tag[0:1];reg paired[0:1];
 reg allocate,retire,loading,load_bank;reg [30:0] maximum;reg [7:0] scale[0:1];
 reg [5:0] input_index,issue_index;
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

 reg [2:0] used;reg [3:0] complete;reg [1:0] head,tail,pending_slot;reg pending;
 reg [31:0] result[0:3];reg [4:0] result_index[0:3];
 wire want_read=rst_n && state[retire]==FULL && issue_index<length[retire] && used<(paired[retire]?4:2);
 wire want_write=rst_n && loading && s_valid;
 wire conflict=want_read && want_write;
 wire ram_read=want_read;
 assign s_ready=rst_n && loading;
 wire input_fire=s_valid && s_ready;
 wire input_second=paired[load_bank] && input_index+1<length[load_bank];
 wire [5:0] input_step=input_second?2:1;
 wire expected_last=input_index+input_step==length[load_bank];
 wire input_bad_last=s_last!=expected_last;
 wire input_bad_value=s_data[30:23]==255 || (input_second && s_data_hi[30:23]==255);
 wire input_good=input_fire && !input_bad_last && !input_bad_value;
 wire [30:0] max_low=s_data[30:0]>maximum?s_data[30:0]:maximum;
 wire [30:0] next_max=input_second && s_data_hi[30:0]>max_low?s_data_hi[30:0]:max_low;
 wire [15:0] compact_low=compact_fp32(s_data),compact_high=compact_fp32(s_data_hi);
 wire [31:0] write_data=paired[load_bank]?{compact_high,compact_low}:
                          input_index[0]?{compact_low,16'b0}:{16'b0,compact_low};
 wire [31:0] write_mask=paired[load_bank] && input_second?32'hffffffff:
                          !paired[load_bank] && input_index[0]?32'hffff0000:32'h0000ffff;
 wire [31:0] ram_data,context_data[0:1];
 assign ram_data=context_data[retire];
 generate for(genvar cb=0;cb<2;cb=cb+1)begin: compact_contexts
  // Two32-bit SP contexts use the SAME four RAMSP128X16 macros as the
  // original64-bit shared context array. A LOAD and a FULL context differ.
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(16),.ADDR_W(4),.DUAL_PORT(0)) payload(
   .clk(clk),.read_en(ram_read && retire==1'(cb)),.read_address(issue_index[4:1]),.read_data(context_data[cb]),
   .write_en(input_good && load_bank==1'(cb)),.write_address(input_index[4:1]),.write_data(write_data),.write_mask(write_mask));
 end endgenerate
 assign cmd_ready=rst_n && !loading && state[allocate]==FREE;
 wire available=state[retire]==FULL && used!=0 && complete[head];
 wire [4:0] index=result_index[head];
 wire second=paired[retire] && {1'b0,index}+1<length[retire];
 wire [5:0] step=second?2:1;
 wire last={1'b0,index}+step==length[retire];
 wire pop=available && (!last || !m_valid || m_ready);
 wire [15:0] low=paired[retire] || !index[0]?result[head][15:0]:result[head][31:16];
 wire [7:0] byte_low=compact_element_byte(low,scale[retire]);
 wire [7:0] byte_high=compact_element_byte(result[head][31:16],scale[retire]);
 reg [255:0] partial,next_partial;
 always @(*)begin
  next_partial=index==0?{32{8'h80}}:partial;
  next_partial[index*8+:8]=byte_low;
  if(second)next_partial[(index+1)*8+:8]=byte_high;
 end
 assign status_valid=rst_n && state[retire]==DONE;
 assign status_code=error[retire];assign status_tag=tag[retire];
 always @(posedge clk)begin
  if(!rst_n)begin
   state[0]<=FREE;state[1]<=FREE;error[0]<=0;error[1]<=0;length[0]<=0;length[1]<=0;
   tag[0]<=0;tag[1]<=0;paired[0]<=0;paired[1]<=0;scale[0]<=127;scale[1]<=127;
   allocate<=0;retire<=0;loading<=0;load_bank<=0;maximum<=0;input_index<=0;issue_index<=0;
   used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;
   m_valid<=0;m_data<=0;m_tag<=0;partial<={32{8'h80}};
  end else begin
   
   case({ram_read,pop})2'b10:used<=used+1'b1;2'b01:used<=used-1'b1;default:;endcase
   pending<=ram_read;
   if(ram_read)begin
    result_index[tail]<=issue_index[4:0];complete[tail]<=0;pending_slot<=tail;tail<=tail+1'b1;
    issue_index<=issue_index+(paired[retire] && issue_index+1<length[retire]?2:1);
   end
   if(pending)begin result[pending_slot]<=ram_data;complete[pending_slot]<=1;end
   if(m_valid && m_ready)m_valid<=0;
   if(pop)begin
    complete[head]<=0;head<=head+1'b1;partial<=next_partial;
    if(last)begin m_valid<=1;m_data<={scale[retire],next_partial};m_tag<=tag[retire];state[retire]<=DONE;end
   end
   if(cmd_valid && cmd_ready)begin
    tag[allocate]<=cmd_tag;length[allocate]<=cmd_length;paired[allocate]<=cmd_pair;error[allocate]<=0;scale[allocate]<=127;
    input_index<=0;maximum<=0;allocate<=!allocate;
    if(cmd_length==0 || cmd_length>32)begin error[allocate]<=3;state[allocate]<=DONE;end
    else begin loading<=1;load_bank<=allocate;state[allocate]<=LOAD;end
   end
   if(input_fire)begin
    if(input_bad_last || input_bad_value)begin
     error[load_bank]<=input_bad_last?1:2;state[load_bank]<=DONE;loading<=0;
    end else begin
     maximum<=next_max;
     if(expected_last)begin scale[load_bank]<=block_scale(next_max);state[load_bank]<=FULL;loading<=0;end
     else input_index<=input_index+input_step;
    end
   end
   if(status_valid && status_ready)begin state[retire]<=FREE;retire<=!retire;issue_index<=0;end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(used>4)$fatal(1,"Pair quant return credit overflow");
  if(ram_read && input_good && retire==load_bank)$fatal(1,"compact quant same-context SP collision");
  if(status_valid && (used!=0 || pending))$fatal(1,"Pair quant released outstanding reads");
  if(loading && paired[load_bank] && input_index[0])$fatal(1,"Pair quant odd input pair address");
 end
`endif
endmodule

module round5_pair_quant_wrapper(
 input clk,rst_n,cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,input cmd_pair,
 input s_valid,output s_ready,input [31:0] s_data,s_data_hi,input s_last,
 output m_valid,input m_ready,output [263:0] m_data,output [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag
);
 round5_pair_quant_block quant(.*);
endmodule
