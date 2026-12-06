`timescale 1ns/1ps
// Original 64x32 logical capacity in SP SRAM. Bounded read/write arbitration
// and two reserved response slots let writes proceed behind stalled outputs.
module kwt_quant_pipe #(parameter PAD_OUTPUT=0)(
 input wire clk,rst_n,cmd_valid,output wire cmd_ready,
 input wire [5:0] cmd_length,input wire [31:0] cmd_tag,
 input wire s_valid,output wire s_ready,input wire [31:0] s_data,input wire s_last,
 output wire m_valid,input wire m_ready,output wire [7:0] m_data,m_scale,
 output wire m_last,output wire [31:0] m_tag,
 output wire status_valid,input wire status_ready,
 output wire [1:0] status_code,output wire [31:0] status_tag
);
 localparam FREE=0,LOAD=1,FULL=2,DONE=3;
 reg [1:0] state[0:1],error[0:1];
 reg [5:0] length[0:1];reg [31:0] tag[0:1];
 reg [30:0] maximum;reg [7:0] scale[0:1];
 reg allocate,retire,loading,load_bank,favor_read;
 reg [4:0] input_index;
 reg [5:0] issue_index;
 `include "fp32_quant_functions.svh"
 reg [1:0] used,complete;
 reg head,tail,pending,pending_slot;
 reg [31:0] result[0:1];reg [4:0] result_index[0:1];
 wire output_valid=used!=0 && complete[head];
 wire [4:0] output_index=result_index[head];
 wire pop=m_valid && m_ready;
 wire [5:0] output_length=PAD_OUTPUT?6'd32:length[retire];
 // Return credit comes only from registered occupancy. A pop creates credit
 // on the next cycle; output ready has no combinational path to input ready.
 wire want_read=rst_n && state[retire]==FULL && issue_index<output_length && used<2;
 wire need_read=want_read && issue_index<length[retire];
 wire want_write=rst_n && loading && s_valid;
 wire conflict=need_read && want_write;
 wire issue=want_read && (!conflict || favor_read);
 wire ram_read=issue && issue_index<length[retire];
 wire input_good=rst_n && s_valid && s_ready && s_last==(input_index==length[load_bank]-1) && s_data[30:23]!=255;
 wire [30:0] next_max=s_data[30:0]>maximum?s_data[30:0]:maximum;
 wire [31:0] ram_data;
 pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(64),.ADDR_W(6),.DUAL_PORT(0)) payload(
  .clk(clk),.read_en(ram_read),.read_address({retire,issue_index[4:0]}),.read_data(ram_data),
  .write_en(input_good),.write_address({load_bank,input_index}),.write_data(s_data),.write_mask(32'hffffffff));
 assign cmd_ready=!loading && state[allocate]==FREE;
 // The shared quantizer router can qualify valid with its destination ready.
 // Advertise the write grant from registered arbitration and read demand,
 // never from s_valid, to keep this interface free of a ready/valid loop.
 assign s_ready=loading && !(need_read && favor_read);
 assign m_valid=state[retire]==FULL && output_valid;
 assign m_data=element_byte(result[head],scale[retire]);
 assign m_scale=scale[retire];assign m_last=output_index==output_length-1;assign m_tag=tag[retire];
 assign status_valid=state[retire]==DONE;
 assign status_code=error[retire];assign status_tag=tag[retire];
 always @(posedge clk)begin
  if(!rst_n)begin
   state[0]<=FREE;state[1]<=FREE;allocate<=0;retire<=0;loading<=0;load_bank<=0;
   input_index<=0;issue_index<=0;maximum<=0;favor_read<=0;
   used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;
  end else begin
   if(conflict)favor_read<=!favor_read;
   case({issue,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)begin complete[head]<=0;head<=!head;end
   if(issue)begin
    result_index[tail]<=issue_index[4:0];tail<=!tail;issue_index<=issue_index+1'b1;
    complete[tail]<=!ram_read;
    if(!ram_read)result[tail]<=0;
   end
   pending<=ram_read;
   if(ram_read)pending_slot<=tail;
   if(pending)begin result[pending_slot]<=ram_data;complete[pending_slot]<=1;end
   if(cmd_valid && cmd_ready)begin
    tag[allocate]<=cmd_tag;length[allocate]<=cmd_length;error[allocate]<=0;scale[allocate]<=127;
    input_index<=0;maximum<=0;allocate<=!allocate;
    if(cmd_length==0 || cmd_length>32)begin error[allocate]<=3;state[allocate]<=DONE;end
    else begin loading<=1;load_bank<=allocate;state[allocate]<=LOAD;end
   end
   if(s_valid && s_ready)begin
    if(s_last!=(input_index==length[load_bank]-1))begin error[load_bank]<=1;state[load_bank]<=DONE;loading<=0;end
    else if(s_data[30:23]==255)begin error[load_bank]<=2;state[load_bank]<=DONE;loading<=0;end
    else begin
     maximum<=next_max;
     if(input_index==length[load_bank]-1)begin scale[load_bank]<=block_scale(next_max);state[load_bank]<=FULL;loading<=0;end
     else input_index<=input_index+1'b1;
    end
   end
   if(pop && m_last)state[retire]<=DONE;
   if(status_valid && status_ready)begin state[retire]<=FREE;retire<=!retire;issue_index<=0;end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(used>2)$fatal(1,"SP quant return credit overflow");
  if(status_valid && (used!=0 || pending))$fatal(1,"SP quant premature owner release");
  if(ram_read && input_good)$fatal(1,"SP quant arbitration collision");
 end
`endif
endmodule
