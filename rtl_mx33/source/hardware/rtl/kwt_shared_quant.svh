`ifndef KWT_SHARED_QUANT_SVH
`define KWT_SHARED_QUANT_SVH
// S0/S1 retain two logical slots and two read-return credits per quantizer.
// Only granted SRAM requests advance the corresponding reader or writer.
module kwt_shared_quant_pipe(
 input clk,rst_n,cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output m_valid,input m_ready,output [7:0] m_data,m_scale,output m_last,output [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag,
 output mem_read_request,mem_write_request,input mem_read_grant,mem_write_grant,
 output mem_read_fire,mem_write_fire,output [5:0] mem_read_address,mem_write_address,
 output [31:0] mem_write_data,input [31:0] mem_read_data
);
 localparam FREE=0,LOAD=1,FULL=2,DONE=3;
 reg [1:0] state[0:1],error[0:1];reg [5:0] length[0:1];reg [31:0] tag[0:1];
 reg [30:0] maximum;reg [7:0] scale[0:1];reg allocate,retire,loading,load_bank;
 reg [4:0] input_index;reg [5:0] issue_index;
 `include "fp32_quant_functions.svh"
 reg [1:0] used,complete;reg head,tail,pending,pending_slot;
 reg [31:0] result[0:1];reg [4:0] result_index[0:1];
 wire [4:0] output_index=result_index[head];wire pop=m_valid && m_ready;
 assign mem_read_request=rst_n && state[retire]==FULL && issue_index<length[retire] && used<2;
 // Potential write credit is independent of upstream valid. A granted empty
 // writer reserves no SRAM operation, and cannot pin the round-robin pointer.
 assign mem_write_request=rst_n && loading;
 wire issue=mem_read_request && mem_read_grant;
 wire ram_read=issue;
 wire input_good=rst_n && s_valid && s_ready && s_last==(input_index==length[load_bank]-1) && s_data[30:23]!=255;
 wire [30:0] next_max=s_data[30:0]>maximum?s_data[30:0]:maximum;
 assign mem_read_fire=ram_read;assign mem_write_fire=input_good;
 assign mem_read_address={retire,issue_index[4:0]};assign mem_write_address={load_bank,input_index};assign mem_write_data=s_data;
 assign cmd_ready=!loading && state[allocate]==FREE;assign s_ready=loading && mem_write_grant;
 assign m_valid=state[retire]==FULL && used!=0 && complete[head];
 assign m_data=element_byte(result[head],scale[retire]);assign m_scale=scale[retire];assign m_last=output_index==length[retire]-1;assign m_tag=tag[retire];
 assign status_valid=state[retire]==DONE;assign status_code=error[retire];assign status_tag=tag[retire];
 always @(posedge clk)begin
  if(!rst_n)begin
   state[0]<=FREE;state[1]<=FREE;allocate<=0;retire<=0;loading<=0;load_bank<=0;input_index<=0;issue_index<=0;maximum<=0;
   used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;
  end else begin
   case({issue,pop})2'b10:used<=used+1'b1;2'b01:used<=used-1'b1;default:;endcase
   if(pop)begin complete[head]<=0;head<=!head;end
   if(issue)begin result_index[tail]<=issue_index[4:0];tail<=!tail;issue_index<=issue_index+1'b1;complete[tail]<=0;end
   pending<=ram_read;if(ram_read)pending_slot<=tail;
   if(pending)begin result[pending_slot]<=mem_read_data;complete[pending_slot]<=1;end
   if(cmd_valid && cmd_ready)begin
    tag[allocate]<=cmd_tag;length[allocate]<=cmd_length;error[allocate]<=0;scale[allocate]<=127;input_index<=0;maximum<=0;allocate<=!allocate;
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
  if(used>2)$fatal(1,"Shared quant return credit overflow");
  if(status_valid && (used!=0 || pending))$fatal(1,"Shared quant released owner before reads drained");
  if(ram_read && input_good)$fatal(1,"Shared quant received simultaneous read/write grants");
 end
`endif
endmodule

module kwt_shared_quant_block(
 input clk,rst_n,cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag,
 output mem_read_request,mem_write_request,input mem_read_grant,mem_write_grant,
 output mem_read_fire,mem_write_fire,output [5:0] mem_read_address,mem_write_address,
 output [31:0] mem_write_data,input [31:0] mem_read_data
);
 wire q_valid,q_ready,q_last;wire [7:0] q_data,q_scale;wire [31:0] q_tag;
 reg [4:0] index;reg [255:0] partial,next_partial;
 assign q_ready=!q_last || !m_valid || m_ready;
 always @(*)begin next_partial=index==0?{32{8'h80}}:partial;next_partial[index*8+:8]=q_data;end
 kwt_shared_quant_pipe quant(.clk(clk),.rst_n(rst_n),.cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_length(cmd_length),.cmd_tag(cmd_tag),
  .s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_last(s_last),.m_valid(q_valid),.m_ready(q_ready),.m_data(q_data),.m_scale(q_scale),.m_last(q_last),.m_tag(q_tag),
  .status_valid(status_valid),.status_ready(status_ready),.status_code(status_code),.status_tag(status_tag),
  .mem_read_request(mem_read_request),.mem_write_request(mem_write_request),.mem_read_grant(mem_read_grant),.mem_write_grant(mem_write_grant),
  .mem_read_fire(mem_read_fire),.mem_write_fire(mem_write_fire),.mem_read_address(mem_read_address),.mem_write_address(mem_write_address),.mem_write_data(mem_write_data),.mem_read_data(mem_read_data));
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

module kwt_quant_shared_payload #(parameter CROSS_PAIR=0)(
 input clk,rst_n,input [3:0] read_request,write_request,read_fire,write_fire,
 input [5:0] read_address[0:3],write_address[0:3],input [31:0] write_data[0:3],
 output [3:0] read_grant,write_grant,output [31:0] read_data[0:3]
);
 generate for(genvar b=0;b<2;b=b+1)begin: banks
  localparam OTHER=CROSS_PAIR?3-b:b+2;
  wire [3:0] requests={write_request[OTHER],read_request[OTHER],write_request[b],read_request[b]};
  reg [1:0] cursor,selected;reg [3:0] grants;reg found;
  always @(*)begin: round_robin
   integer index;
   grants=0;selected=cursor;found=0;
   for(integer k=0;k<4;k=k+1)begin
    index=(int'(cursor)+k)&3;
    if(!found && requests[index])begin grants[index]=rst_n;selected=2'(index);found=1;end
   end
  end
  always @(posedge clk)begin
   if(!rst_n)cursor<=0;
   else if(found)cursor<=selected+2'd1;
  end
  assign read_grant[b]=grants[0];assign write_grant[b]=grants[1];assign read_grant[OTHER]=grants[2];assign write_grant[OTHER]=grants[3];
  wire rd=read_fire[b] || read_fire[OTHER],wr=write_fire[b] || write_fire[OTHER];
  wire [6:0] ram_read_address=read_fire[OTHER]?{1'b1,read_address[OTHER]}:{1'b0,read_address[b]};
  wire [6:0] ram_write_address=write_fire[OTHER]?{1'b1,write_address[OTHER]}:{1'b0,write_address[b]};
  wire [31:0] ram_write_data=write_fire[OTHER]?write_data[OTHER]:write_data[b];wire [31:0] ram_read_data;
  assign read_data[b]=ram_read_data;assign read_data[OTHER]=ram_read_data;
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.DUAL_PORT(0)) storage(
   .clk(clk),.read_en(rst_n && rd),.read_address(ram_read_address),.read_data(ram_read_data),
   .write_en(rst_n && wr),.write_address(ram_write_address),.write_data(ram_write_data),.write_mask(32'hffffffff));
`ifndef SYNTHESIS
  integer waits[0:3];
  always @(posedge clk)begin
   if(!rst_n)for(integer k=0;k<4;k=k+1)waits[k]=0;
   else begin
    if($countones(grants)>1 || (rd && wr))$fatal(1,"Shared quant bank issued multiple SP operations");
    if((read_fire[b] && !read_grant[b]) || (read_fire[OTHER] && !read_grant[OTHER]) || (write_fire[b] && !write_grant[b]) || (write_fire[OTHER] && !write_grant[OTHER]))$fatal(1,"Shared quant bank operation without grant");
    for(integer k=0;k<4;k=k+1)begin
     if(requests[k] && !grants[k])waits[k]=waits[k]+1;else waits[k]=0;
     if(waits[k]>3)$fatal(1,"Shared quant bank starved an eligible request");
    end
   end
  end
`endif
 end endgenerate
endmodule
`endif
