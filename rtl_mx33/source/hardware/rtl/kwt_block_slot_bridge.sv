// BCR0 read-address adapter and independent descriptor/ACK DMA client.
// Logical parameter addresses remain the B0 op/tile coordinates. Physical
// payload lives in two 4,608-byte slots plus two independent small-parameter
// epochs, all in a 16-KiB window. No payload cache is added here.
module kwt_block_slot_bridge(
 input clk,rst_n,enable,cancel,producer_quiescent,frontend_idle,
 input [15:0] epoch,input [31:0] parameter_base,
 input [1:0] client_valid,output reg [1:0] client_ready,
 input [31:0] client_address[0:1],
 output reg [1:0] mapped_valid,input [1:0] mapped_ready,
 output reg [31:0] mapped_address[0:1],
 input [1:0] weight_response,loading_complete,client_idle,
 output control_rvalid,input control_rready,output [31:0] control_raddr,output [15:0] control_rtag,
 input control_rsp_valid,output control_rsp_ready,input [255:0] control_rsp_data,
 input [15:0] control_rsp_tag,input control_rsp_error,
 output control_wvalid,input control_wready,output [31:0] control_waddr,
 output [255:0] control_wdata,output [31:0] control_wmask,output [15:0] control_wtag,
 input control_wrsp_valid,input [15:0] control_wrsp_tag,input control_wrsp_error,
 output idle,recovery_ready,output reg fault,
 output [2:0] slot0_state,slot1_state
);
 localparam CTRL_IDLE=0,DESC_REQ=1,DESC_WAIT=2,ACK_REQ=3,ACK_WAIT=4,QUIESCE_REQ=5,QUIESCE_WAIT=6;
 reg [2:0] control_state;reg next_poll,poll_slot;
 reg [4:0] poll_delay;
 reg recovery_pending,quiescence_seen;reg [15:0] cancelled_epoch;reg [1:0] recovery_scanned;
 reg [1:0] context_valid,context_slot;
 reg [15:0] context_epoch[0:1];reg [31:0] context_generation[0:1];reg [3:0] context_block[0:1];
 wire [1:0] take_ready,take_slot;reg [1:0] take_valid,is_weight,is_parameter;
 reg [3:0] request_block[0:1];reg [12:0] request_offset[0:1];
 wire [15:0] take_epoch[0:1];wire [31:0] take_generation[0:1];
 wire [1:0] read_issue=client_valid & client_ready & is_weight;
 wire [1:0] owner_live={context_valid[1] && (context_slot[1]?slot1_state:slot0_state)==2,
                        context_valid[0] && (context_slot[0]?slot1_state:slot0_state)==2};
 wire ack_valid,ack_slot,ack_aborted,credit_error,submit_ready,reject_valid;
 wire [15:0] ack_epoch;wire [31:0] ack_generation;wire [3:0] ack_block;wire [2:0] reject_reason;
 wire [15:0] slot0_epoch,slot1_epoch;
 wire descriptor_identity=control_rsp_data[63:32]!=0 && control_rsp_data[63:32]==control_rsp_data[255:224] &&
     control_rsp_data[79:72]=={7'b0,poll_slot} && control_rsp_data[191:160]==32'h42435230;
 wire descriptor_candidate=control_state==DESC_WAIT && control_rsp_valid && !control_rsp_error &&
     control_rsp_tag==control_rtag && descriptor_identity && !cancel &&
     ((enable && !recovery_pending) || (recovery_pending && quiescence_seen && control_rsp_data[31:0]=={16'b0,cancelled_epoch}));
 wire descriptor_shape=control_rsp_data[31:16]==0 && control_rsp_data[71:68]==0 &&
     control_rsp_data[127:112]==0 && control_rsp_data[159:136]==0 && control_rsp_data[223:192]==0 &&
     control_rsp_data[87:80]==segment(control_rsp_data[67:64]) && control_rsp_data[95:88]==tile(control_rsp_data[67:64]);
 wire descriptor_valid=descriptor_candidate && descriptor_shape;
 wire recovery_done=recovery_pending && quiescence_seen && (&recovery_scanned) &&
     (slot0_state==0 || slot0_epoch!=cancelled_epoch) && (slot1_state==0 || slot1_epoch!=cancelled_epoch) &&
     control_state==CTRL_IDLE && !ack_valid && frontend_idle;
 wire ack_ready=control_state==ACK_WAIT && control_wrsp_valid && !control_wrsp_error && control_wrsp_tag==control_wtag;
 kwt_block_slot_credit credit(
  .clk(clk),.rst_n(rst_n),.clear_error(recovery_done),.active_epoch(recovery_pending?cancelled_epoch:epoch),
  .submit_valid(descriptor_valid),.submit_ready(submit_ready),.submit_slot(poll_slot),
  .submit_epoch(control_rsp_data[15:0]),.submit_generation(control_rsp_data[63:32]),
  .submit_block(control_rsp_data[67:64]),.submit_bytes(control_rsp_data[111:96]),.submit_packets(control_rsp_data[135:128]),
  .reject_valid(reject_valid),.reject_reason(reject_reason),
  .take_valid(take_valid),.take_ready(take_ready),.take_block(request_block),.take_slot(take_slot),
  .take_epoch(take_epoch),.take_generation(take_generation),
  .read_issue(read_issue),.read_response(weight_response),.complete(loading_complete),.client_idle(client_idle),
  .complete_epoch(context_epoch),.complete_generation(context_generation),
  .abort_valid(cancel || (recovery_pending && !descriptor_valid)),.abort_epoch(recovery_pending?cancelled_epoch:epoch),
  .abort_quiescent((producer_quiescent || quiescence_seen) && frontend_idle),
  .ack_valid(ack_valid),.ack_ready(ack_ready),.ack_slot(ack_slot),.ack_epoch(ack_epoch),
  .ack_generation(ack_generation),.ack_block(ack_block),.ack_aborted(ack_aborted),
  .state0(slot0_state),.state1(slot1_state),.slot0_epoch(slot0_epoch),.slot1_epoch(slot1_epoch),.protocol_error(credit_error));
 always @* begin
  mapped_valid=0;client_ready=0;take_valid=0;is_weight=0;is_parameter=0;
  for(integer c=0;c<2;c=c+1)begin
   mapped_address[c]=client_address[c];request_block[c]=0;request_offset[c]=0;
   is_parameter[c]=client_address[c]>=32'ha0000000 && client_address[c]<32'ha0020000;
   is_weight[c]=is_parameter[c] && client_address[c][15:0]<55296;
   if(is_weight[c])begin
    request_block[c]=4'(int'(client_address[c][15:0])/4608);
    request_offset[c]=13'(int'(client_address[c][15:0])%4608);
    if(owner_live[c] && context_epoch[c]==epoch && context_block[c]==request_block[c])begin
     mapped_address[c]=32'ha0000000+(context_slot[c]?4608:0)+32'(request_offset[c]);
     mapped_valid[c]=client_valid[c] && !cancel && !recovery_pending;client_ready[c]=mapped_ready[c] && !cancel && !recovery_pending;
    end else if(!owner_live[c] && !cancel && !recovery_pending)take_valid[c]=client_valid[c];
   end else begin
    if(is_parameter[c])mapped_address[c]=32'ha0002400+(parameter_base[16]?2560:0)+32'(client_address[c][15:0])-55296;
    mapped_valid[c]=client_valid[c] && !cancel && !recovery_pending;client_ready[c]=mapped_ready[c] && !cancel && !recovery_pending;
   end
   if(is_parameter[c] && (client_address[c][16]!=parameter_base[16] || client_address[c][15:0]>=57856))begin
    mapped_valid[c]=0;client_ready[c]=0;take_valid[c]=0;
   end
  end
 end
 wire quiescence_read=control_state==QUIESCE_REQ || control_state==QUIESCE_WAIT;
 assign control_rvalid=(control_state==DESC_REQ || control_state==QUIESCE_REQ) && (enable || recovery_pending) && !cancel;
 assign control_raddr=quiescence_read?32'ha00038c0:32'ha0003800+(poll_slot?32:0);
 assign control_rtag=quiescence_read?16'hbcfe:16'hbc00+16'(poll_slot);
 assign control_rsp_ready=1;
 assign control_wvalid=control_state==ACK_REQ;
 assign control_waddr=32'ha0003840+(ack_slot?32:0);
 assign control_wmask=32'hffffffff;
 assign control_wtag=16'hbca0+16'(ack_slot);
 function automatic [7:0] segment(input [3:0] block_id);
  segment=block_id<4?8'(block_id):block_id<8?8'd6:8'd8;
 endfunction
 function automatic [7:0] tile(input [3:0] block_id);
  tile=block_id<4?8'd0:block_id<8?8'(block_id-4):8'(block_id-8);
 endfunction
 assign control_wdata={ack_generation,{31'b0,ack_aborted},32'h42435230,32'd128,32'd4608,
                      tile(ack_block),segment(ack_block),{7'b0,ack_slot},{4'b0,ack_block},
                      ack_generation,{16'b0,ack_epoch}};
 assign recovery_ready=!recovery_pending && !fault;
 assign idle=!recovery_pending && control_state==CTRL_IDLE && !ack_valid &&
     (slot0_state==0 || (slot0_state==1 && slot0_epoch!=epoch)) &&
     (slot1_state==0 || (slot1_state==1 && slot1_epoch!=epoch));
 always @(posedge clk)begin
  if(!rst_n)begin
   control_state<=CTRL_IDLE;next_poll<=0;poll_slot<=0;poll_delay<=0;fault<=0;context_valid<=0;context_slot<=0;
   recovery_pending<=0;quiescence_seen<=0;cancelled_epoch<=0;recovery_scanned<=0;
   for(integer c=0;c<2;c=c+1)begin context_epoch[c]<=0;context_generation[c]<=0;context_block[c]<=0;end
  end else begin
   if(poll_delay!=0)poll_delay<=poll_delay-1'b1;
   if(cancel && !recovery_pending)begin
    recovery_pending<=1;cancelled_epoch<=epoch;quiescence_seen<=producer_quiescent;recovery_scanned<=0;
   end
   if(recovery_pending && producer_quiescent)quiescence_seen<=1;
   if(credit_error || (reject_valid && (reject_reason==4 || reject_reason==5)))fault<=1;
   for(integer c=0;c<2;c=c+1)begin
    if(context_valid[c] && !owner_live[c])context_valid[c]<=0;
    if(take_valid[c] && take_ready[c])begin
     context_valid[c]<=1;context_slot[c]<=take_slot[c];context_epoch[c]<=take_epoch[c];
     context_generation[c]<=take_generation[c];context_block[c]<=request_block[c];
    end
    if(client_valid[c] && is_parameter[c] && (client_address[c][16]!=parameter_base[16] || client_address[c][15:0]>=57856))fault<=1;
   end
   case(control_state)
    CTRL_IDLE:begin
     if(ack_valid)control_state<=ACK_REQ;
     else if(recovery_pending && !cancel)begin
      if(!quiescence_seen && poll_delay==0)control_state<=QUIESCE_REQ;
      else if(quiescence_seen)begin
       if(!recovery_scanned[0] && slot0_state==0)begin poll_slot<=0;control_state<=DESC_REQ;end
       else if(!recovery_scanned[1] && slot1_state==0)begin poll_slot<=1;control_state<=DESC_REQ;end
      end
     end
     else if(enable && !cancel && poll_delay==0)begin
      if((next_poll?slot1_state:slot0_state)==0)begin poll_slot<=next_poll;control_state<=DESC_REQ;end
      else if((next_poll?slot0_state:slot1_state)==0)begin poll_slot<=!next_poll;control_state<=DESC_REQ;end
     end
    end
    DESC_REQ:if(cancel || (!enable && !recovery_pending))control_state<=CTRL_IDLE;else if(control_rvalid && control_rready)control_state<=DESC_WAIT;
    DESC_WAIT:if(control_rsp_valid)begin
     if(control_rsp_error || control_rsp_tag!=control_rtag)fault<=1;
     if(descriptor_candidate && !descriptor_shape)fault<=1;
     if(recovery_pending && quiescence_seen && !control_rsp_error && control_rsp_tag==control_rtag)recovery_scanned[poll_slot]<=1;
     next_poll<=!poll_slot;poll_delay<=15;control_state<=CTRL_IDLE;
    end
    ACK_REQ:if(control_wvalid && control_wready)control_state<=ACK_WAIT;
    ACK_WAIT:if(control_wrsp_valid)begin
     if(control_wrsp_error || control_wrsp_tag!=control_wtag)fault<=1;
     control_state<=CTRL_IDLE;
    end
    QUIESCE_REQ:if(cancel)control_state<=CTRL_IDLE;else if(control_rvalid && control_rready)control_state<=QUIESCE_WAIT;
    QUIESCE_WAIT:if(control_rsp_valid)begin
     if(control_rsp_error || control_rsp_tag!=control_rtag)fault<=1;
     else if(control_rsp_data[31:0]=={16'b0,cancelled_epoch})quiescence_seen<=1;
     poll_delay<=15;control_state<=CTRL_IDLE;
    end
    default:control_state<=CTRL_IDLE;
   endcase
   if(recovery_done)begin recovery_pending<=0;quiescence_seen<=0;recovery_scanned<=0;fault<=0;end
  end
 end
endmodule
