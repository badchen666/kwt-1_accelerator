// Internal cache-line interface; external transactions are exclusively 32-bit ICB.
module kwt_dma_sysbus32(
 input clk,rst_n,
 input req_valid,output req_ready,input req_read,input [31:0] req_addr,
 input [255:0] req_wdata,input [31:0] req_wmask,
 output rsp_valid,input rsp_ready,output [255:0] rsp_data,output rsp_error,
 output icb_cmd_valid,input icb_cmd_ready,output icb_cmd_read,
 output [31:0] icb_cmd_addr,icb_cmd_wdata,output [3:0] icb_cmd_wmask,
 input icb_rsp_valid,output icb_rsp_ready,input [31:0] icb_rsp_rdata,input icb_rsp_err
);
 localparam IDLE=2'd0,SEND=2'd1,WAIT_RSP=2'd2,RETURN=2'd3;
 reg [1:0] state;
 reg reading,error;
 reg [31:0] address,mask;
 reg [255:0] data,result;
 reg [2:0] word_index;
 // Queue occupancy alone controls upstream ready. Empty-queue descriptors
 // fall through to the active state; a blocked command is latched there.
 // The final wide response may hand ownership directly to a queued/new line.
 wire final_response=state==WAIT_RSP && word_index==7 && icb_rsp_valid;
 reg saved_valid,saved_error;reg [255:0] saved_result;
 wire produced=state==RETURN || final_response;
 wire produced_error=error || (final_response && icb_rsp_err);
 wire [255:0] produced_data=final_response && reading ? {icb_rsp_rdata,result[223:0]}:result;
 // Downstream ready only updates this registered response slot. It never
 // controls command issue, owner handoff, or upstream request readiness.
 wire retire_to_slot=produced && !saved_valid;
 wire accepting=state==IDLE || retire_to_slot;
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin saved_valid<=0;saved_error<=0;saved_result<=0;end
  else begin
   if(saved_valid && rsp_ready)saved_valid<=0;
   if(retire_to_slot && !rsp_ready)begin saved_valid<=1;saved_result<=produced_data;saved_error<=produced_error;end
  end
 end
 reg queued_valid;reg [320:0] queued_descriptor;
 wire line_valid=queued_valid || req_valid;
 wire [320:0] line_descriptor=queued_valid?queued_descriptor:{req_read,req_addr,req_wmask,req_wdata};
 wire line_read;wire [31:0] line_addr,line_wmask;wire [255:0] line_wdata;
 assign req_ready=!queued_valid;
 assign {line_read,line_addr,line_wmask,line_wdata}=line_descriptor;
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin queued_valid<=0;queued_descriptor<=0;end
  else begin
   if(accepting && queued_valid)queued_valid<=0;
   if(req_valid && req_ready && !(accepting && !queued_valid))begin
    queued_valid<=1;queued_descriptor<={req_read,req_addr,req_wmask,req_wdata};
   end
  end
 end
 wire request_legal=line_addr[31:19]==13'h1400 && line_addr[4:0]==0;
 wire first_word=accepting && line_valid && request_legal;
 // Reuse the single native credit only when its old response is consumed.
 wire next_word=state==WAIT_RSP && icb_rsp_valid && word_index!=7;
 wire [2:0] command_index=word_index+{2'b0,next_word};
 assign rsp_valid=saved_valid || produced;
 assign rsp_data=saved_valid?saved_result:produced_data;
 assign rsp_error=saved_valid?saved_error:produced_error;
 assign icb_cmd_valid=state==SEND || first_word || next_word;
 assign icb_cmd_read=first_word ? line_read:reading;
 // Accepted line bases are 32-byte aligned, so no carry chain is needed.
 assign icb_cmd_addr=first_word ? line_addr:{address[31:5],command_index,2'b0};
 assign icb_cmd_wdata=first_word ? line_wdata[31:0]:data[command_index*32+:32];
 assign icb_cmd_wmask=first_word ? line_wmask[3:0]:mask[command_index*4+:4];
 assign icb_rsp_ready=state==WAIT_RSP;
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin state<=IDLE;reading<=0;error<=0;address<=0;mask<=0;data<=0;result<=0;word_index<=0;end
  else if(accepting && line_valid)begin
    reading<=line_read;address<=line_addr;mask<=line_wmask;data<=line_wdata;
    result<=0;word_index<=0;error<=0;
    if(!request_legal)begin error<=1;state<=RETURN;end
    else state<=icb_cmd_ready ? WAIT_RSP:SEND;
  end else case(state)
   SEND:if(icb_cmd_ready)state<=WAIT_RSP;
   WAIT_RSP:if(icb_rsp_valid)begin
    if(reading)result[word_index*32+:32]<=icb_rsp_rdata;
    error<=error|icb_rsp_err;
    if(word_index==7)state<=!saved_valid ? IDLE:RETURN;
    else begin word_index<=word_index+1'b1;state<=icb_cmd_ready ? WAIT_RSP:SEND;end
   end
   RETURN:if(retire_to_slot)state<=IDLE;
   default:state<=IDLE;
  endcase
 end
endmodule
