`ifndef KWT_LOAN_QUANT_SVH
`define KWT_LOAN_QUANT_SVH
// Four V contexts or two normal contexts use an external, explicitly leased
// SP payload. Ownership includes packet, status and read-return lifetime.
module kwt_loan_quant_pipe(
 input clk,rst_n,v_mode,
 input [1:0] v_cmd_context,v_s_context,input [4:0] v_s_index,
 input cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output m_valid,input m_ready,output [7:0] m_data,m_scale,output m_last,output [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag,
 input accept_new,output idle,
 output mem_read_request,mem_write_request,input mem_read_grant,mem_write_grant,
 output mem_read_fire,mem_write_fire,output [6:0] mem_read_address,mem_write_address,
 output [31:0] mem_write_data,input [31:0] mem_read_data
);
 localparam FREE=0,LOAD=1,FULL=2,DONE=3;
 reg [1:0] state[0:3],error[0:3];
 reg [5:0] length[0:3];reg [31:0] tag[0:3];reg [7:0] scale[0:3];
 reg [30:0] maximum[0:3];reg [4:0] loaded_index[0:3];
 reg [1:0] allocate,retire,normal_load_bank;reg mode_d;
 reg loading;reg [5:0] issue_index;
 wire [1:0] load_bank=v_mode?v_s_context:normal_load_bank;
 wire [4:0] input_index=loaded_index[load_bank];
 wire input_owner=v_mode?state[load_bank]==LOAD:loading;
 wire [1:0] allocate_context=v_mode?v_cmd_context:allocate;
 wire correct_index=!v_mode || v_s_index==input_index;
 `include "fp32_quant_functions.svh"
 reg [1:0] used,complete;reg head,tail,pending,pending_slot;
 reg [31:0] result[0:1];reg [4:0] result_index[0:1];
 wire output_valid=used!=0 && complete[head];
 wire [4:0] output_index=result_index[head];
 wire pop=m_valid && m_ready;
 wire want_read=rst_n && state[retire]==FULL && issue_index<length[retire] && used<2;
 assign mem_read_request=want_read;
 // Potential write demand must not depend on upstream valid: no ready loop.
 assign mem_write_request=rst_n && input_owner;
 wire issue=want_read && mem_read_grant;
 wire ram_read=issue;
 wire input_good=rst_n && s_valid && s_ready && correct_index && s_last==(input_index==length[load_bank]-1) && s_data[30:23]!=255;
 wire [30:0] next_max=s_data[30:0]>maximum[load_bank]?s_data[30:0]:maximum[load_bank];
 wire [31:0] ram_data=mem_read_data;
 assign mem_read_fire=ram_read;assign mem_write_fire=input_good;
 assign mem_read_address={retire,issue_index[4:0]};
 assign mem_write_address={load_bank,input_index};assign mem_write_data=s_data;
 assign idle=state[0]==FREE && state[1]==FREE && state[2]==FREE && state[3]==FREE &&
             used==0 && !pending && !loading;
 assign cmd_ready=rst_n && mode_d==v_mode && accept_new && state[allocate_context]==FREE && (v_mode?v_cmd_context==allocate:!loading);
 // Inputs for an existing owner may still drain when new commands are barred.
 assign s_ready=input_owner && mem_write_grant;
 assign m_valid=state[retire]==FULL && output_valid;
 assign m_data=element_byte(result[head],scale[retire]);assign m_scale=scale[retire];
 assign m_last=output_index==length[retire]-1;assign m_tag=tag[retire];
 assign status_valid=state[retire]==DONE;assign status_code=error[retire];assign status_tag=tag[retire];
 always @(posedge clk)begin
  if(!rst_n)begin
   for(integer c=0;c<4;c=c+1)begin state[c]<=FREE;loaded_index[c]<=0;maximum[c]<=0;end
   mode_d<=v_mode;allocate<=0;retire<=0;loading<=0;normal_load_bank<=0;issue_index<=0;
   used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;
  end else begin
   mode_d<=v_mode;
   if(mode_d!=v_mode)begin allocate<=0;retire<=0;normal_load_bank<=0;issue_index<=0;end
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
    for(integer c=0;c<4;c=c+1)if(state[c]!=FREE)$fatal(1,"Loan quant mode changed with a live owner");
    if(used!=0 || pending || loading)$fatal(1,"Loan quant mode changed without empty reset cursors");
   end
   previous_mode<=v_mode;
   if(used>2)$fatal(1,"Loan quant return credit overflow");
   if(status_valid && (used!=0 || pending))$fatal(1,"Loan quant context released with pending reads");
   if(ram_read && input_good)$fatal(1,"Loan quant SP read/write collision");
   if(!v_mode && (allocate[1] || retire[1] || normal_load_bank[1]))$fatal(1,"Loan legacy mode escaped its two slots");
  end
 end
`endif
endmodule

module kwt_loan_quant_block(
 input clk,rst_n,v_mode,input [1:0] v_cmd_context,v_s_context,input [4:0] v_s_index,
 input cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag,
 input accept_new,output idle,
 output mem_read_request,mem_write_request,input mem_read_grant,mem_write_grant,
 output mem_read_fire,mem_write_fire,output [6:0] mem_read_address,mem_write_address,
 output [31:0] mem_write_data,input [31:0] mem_read_data
);
 wire q_valid,q_ready,q_last,q_status_valid,q_status_ready,pipe_idle;wire [7:0] q_data,q_scale;wire [31:0] q_tag;
 reg [4:0] index;reg [255:0] partial,next_partial;
 assign idle=pipe_idle && !m_valid && index==0;
 assign q_ready=!q_last || !m_valid || m_ready;
 // In V mode the full packet must leave the wrapper before its context is
 // reusable. Legacy mode retains the accepted original channel timing.
 assign status_valid=q_status_valid && (!v_mode || !m_valid);
 assign q_status_ready=status_ready && (!v_mode || !m_valid);
 always @(*)begin next_partial=index==0?{32{8'h80}}:partial;next_partial[index*8+:8]=q_data;end
 kwt_loan_quant_pipe quant(.accept_new(accept_new),.idle(pipe_idle),
  .mem_read_request(mem_read_request),.mem_write_request(mem_write_request),.mem_read_grant(mem_read_grant),.mem_write_grant(mem_write_grant),
  .mem_read_fire(mem_read_fire),.mem_write_fire(mem_write_fire),.mem_read_address(mem_read_address),.mem_write_address(mem_write_address),
  .mem_write_data(mem_write_data),.mem_read_data(mem_read_data),.clk(clk),.rst_n(rst_n),.v_mode(v_mode),.v_cmd_context(v_cmd_context),.v_s_context(v_s_context),.v_s_index(v_s_index),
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

// Two 128x32 SP banks, exactly the S0/S1 physical payload budget. Normal
// owners have 64 words each. V owners 0/1 exclusively borrow both halves.
// Lease control deliberately survives frontend reset, including cancel.
module kwt_quant_loan_payload #(parameter CROSS_PAIR=0)(
 input clk,rst_n,enable,request_v,input [3:0] frontend_idle,
 input [3:0] read_request,write_request,read_fire,write_fire,
 input [6:0] read_address[0:3],write_address[0:3],input [31:0] write_data[0:3],
 output [3:0] read_grant,write_grant,output [31:0] read_data[0:3],
 output reg borrowed,output normal_ready,v_ready,output [3:0] accept_new
);
 reg [1:0] quiet;
 wire no_operation=!(|read_fire) && !(|write_fire);
 wire drained=(&frontend_idle) && no_operation;
 assign normal_ready=!borrowed && !request_v && quiet==2;
 assign v_ready=borrowed && request_v;
 assign accept_new=enable?borrowed?(request_v?4'b0011:4'b0000):(!request_v?4'b1111:4'b0000):4'b0000;
 always @(posedge clk)begin
  if(!rst_n)begin borrowed<=0;quiet<=0;end
  else begin
   // Two fully quiet clocks quarantine the synchronous SRAM return tail.
   if(!drained)quiet<=0;else if(quiet!=2)quiet<=quiet+1'b1;
   if(borrowed!=request_v && drained && quiet==2)begin borrowed<=request_v;quiet<=0;end
  end
 end
 generate for(genvar b=0;b<2;b=b+1)begin: banks
  localparam OTHER=CROSS_PAIR?3-b:b+2;
  wire [3:0] requests={write_request[OTHER] && !borrowed,read_request[OTHER] && !borrowed,write_request[b],read_request[b]};
  reg [1:0] cursor,selected;reg [3:0] grants;reg found;
  always @(*)begin: round_robin
   integer index;
   grants=0;selected=cursor;found=0;
   for(integer k=0;k<4;k=k+1)begin
    index=(int'(cursor)+k)&3;
    if(!found && requests[index])begin grants[index]=rst_n && enable;selected=2'(index);found=1;end
   end
  end
  always @(posedge clk)begin
   if(!rst_n || !enable)cursor<=0;
   else if(found)cursor<=selected+2'd1;
  end
  assign read_grant[b]=grants[0];assign write_grant[b]=grants[1];
  assign read_grant[OTHER]=grants[2];assign write_grant[OTHER]=grants[3];
  wire rd=read_fire[b] || read_fire[OTHER],wr=write_fire[b] || write_fire[OTHER];
  wire [6:0] ra=borrowed?read_address[b]:read_fire[OTHER]?{1'b1,read_address[OTHER][5:0]}:{1'b0,read_address[b][5:0]};
  wire [6:0] wa=borrowed?write_address[b]:write_fire[OTHER]?{1'b1,write_address[OTHER][5:0]}:{1'b0,write_address[b][5:0]};
  wire [31:0] wd=write_fire[OTHER]?write_data[OTHER]:write_data[b],data;
  assign read_data[b]=data;assign read_data[OTHER]=data;
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.ADDR_W(7),.DUAL_PORT(0)) storage(
   .clk(clk),.read_en(rst_n && enable && rd),.read_address(ra),.read_data(data),
   .write_en(rst_n && enable && wr),.write_address(wa),.write_data(wd),.write_mask(32'hffffffff));
`ifndef SYNTHESIS
  integer waits[0:3];
  always @(posedge clk)begin
   if(!rst_n || !enable)for(integer k=0;k<4;k=k+1)waits[k]=0;
   else begin
    if($countones(grants)>1 || (rd && wr))$fatal(1,"Loan payload SP collision");
    if(borrowed && (read_fire[OTHER] || write_fire[OTHER]))$fatal(1,"Loan payload normal owner accessed borrowed partition");
    if((read_fire[b] && !read_grant[b]) || (read_fire[OTHER] && !read_grant[OTHER]) ||
       (write_fire[b] && !write_grant[b]) || (write_fire[OTHER] && !write_grant[OTHER]))$fatal(1,"Loan payload operation without grant");
    if(!borrowed && ((read_fire[b] && read_address[b][6]) || (write_fire[b] && write_address[b][6]) ||
       (read_fire[OTHER] && read_address[OTHER][6]) || (write_fire[OTHER] && write_address[OTHER][6])))$fatal(1,"Loan normal owner escaped 64-word partition");
    for(integer k=0;k<4;k=k+1)begin
     if(requests[k] && !grants[k])waits[k]=waits[k]+1;else waits[k]=0;
     if(waits[k]>3)$fatal(1,"Loan payload request starved");
    end
   end
  end
`endif
 end endgenerate
endmodule
`endif
