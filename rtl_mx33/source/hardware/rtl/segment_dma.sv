// Shared ordered DMA transport. Metadata is captured at source acceptance,
// including the command held inside kwt_dma_queues. One global eight-credit pool.
module segment_dma # (parameter N=5, OW=3, CONTROL_WRITE_CLIENT=-1,TOTAL_CREDITS=8,MAX_READS=6)(
 input clk,rst_n,stop_new,
 input [N-1:0] rv, output [N-1:0] rr,
 input [31:0] ra[0:N-1], input [15:0] rt[0:N-1],
 output [N-1:0] rsv, input [N-1:0] rsr,
 output [255:0] rsd, output [15:0] rst, output rse,
 input [N-1:0] wv, output [N-1:0] wr,
 input [31:0] wa[0:N-1],wm[0:N-1], input [255:0] wd[0:N-1],input [15:0] wt[0:N-1],
 output [N-1:0] wsv, output [15:0] wst, output wse,
 output [N-1:0] client_idle,output idle,fault,
 output dma_valid,input dma_ready,output dma_read,output [31:0] dma_addr,
 output [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error
);
 reg [OW-1:0] next_r,chosen,locked_owner; reg locked;
 reg [OW-1:0] ro[0:15],wo[0:15];reg [3:0] rh,rrt,wh,wwt;
 reg [4:0] rc[0:N-1],wc[0:N-1];
 wire qrr,qwr,qrsv,qwsv; wire [3:0] used,reads;
 reg [OW-1:0] chosen_w;reg found,found_w;
 integer ix;
 always @* begin
  chosen=locked_owner;found=0;chosen_w=0;found_w=0;
  if(!locked)begin
   chosen=0;
   for(integer j=0;j<N;j=j+1)begin
    ix=(int'(next_r)+j)%N;
    if(!found && rv[ix])begin chosen=OW'(ix);found=1;end
   end
  end
  for(integer j=0;j<N;j=j+1)if(j==CONTROL_WRITE_CLIENT && wv[j])begin chosen_w=OW'(j);found_w=1;end
  for(integer j=0;j<N;j=j+1)if(!found_w && wv[j])begin chosen_w=OW'(j);found_w=1;end
  if(stop_new && CONTROL_WRITE_CLIENT>=0)begin chosen=OW'(CONTROL_WRITE_CLIENT);chosen_w=OW'(CONTROL_WRITE_CLIENT);end
 end
 wire read_allowed=!stop_new || (CONTROL_WRITE_CLIENT>=0 && chosen==CONTROL_WRITE_CLIENT);
 wire write_allowed=!stop_new || (CONTROL_WRITE_CLIENT>=0 && chosen_w==CONTROL_WRITE_CLIENT);
 wire rfire=rv[chosen] && qrr && read_allowed;
 wire wfire=wv[chosen_w] && qwr && write_allowed;
 wire rpop=qrsv && (stop_new || rsr[ro[rh]]),wpop=qwsv;
 generate for(genvar c=0;c<N;c=c+1)begin: clients
  assign rr[c]=qrr && chosen==c && read_allowed;
  assign wr[c]=qwr && chosen_w==c && write_allowed;
  // Responses remain visible while stopping new requests. Error detection in
  // a client may itself assert stop_new; gating valid with that signal would
  // create a combinational error -> stop -> valid -> error feedback loop.
  assign rsv[c]=qrsv && ro[rh]==c;
  assign wsv[c]=qwsv && wo[wh]==c;
  assign client_idle[c]=rc[c]==0 && wc[c]==0;
  always @(posedge clk)begin
   if(!rst_n)begin rc[c]<=0;wc[c]<=0;end
   else begin
    rc[c]<=rc[c]+(rfire && chosen==c)-(rpop && ro[rh]==c);
    wc[c]<=wc[c]+(wfire && chosen_w==c)-(wpop && wo[wh]==c);
   end
  end
 end endgenerate
 // During abort, all previously accepted payload commands still drain. Only
 // the independent control client may accept new commands for quiescence/ACK.
 kwt_dma_queues #(.CREDIT_LIMIT(TOTAL_CREDITS),.READ_LIMIT(MAX_READS)) queues(.clk(clk),.rst_n(rst_n),.stop_new(stop_new && CONTROL_WRITE_CLIENT<0),.reserve_writes(1'b1),.w_urgent(wv[chosen_w] && write_allowed),
  .r_valid(rv[chosen] && read_allowed),.r_ready(qrr),.r_addr(ra[chosen]),.r_tag(rt[chosen]),
  .r_rsp_valid(qrsv),.r_rsp_ready(stop_new || rsr[ro[rh]]),.r_rsp_data(rsd),.r_rsp_tag(rst),.r_rsp_error(rse),
  .w_valid(wv[chosen_w] && write_allowed),.w_ready(qwr),.w_addr(wa[chosen_w]),.w_data(wd[chosen_w]),.w_mask(wm[chosen_w]),.w_tag(wt[chosen_w]),
  .w_rsp_valid(qwsv),.w_rsp_ready(1'b1),.w_rsp_tag(wst),.w_rsp_error(wse),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
  .outstanding(used),.read_outstanding(reads),.idle(idle),.fault(fault));
 always @(posedge clk)begin
  if(!rst_n)begin next_r<=0;locked<=0;locked_owner<=0;rh<=0;rrt<=0;wh<=0;wwt<=0;end
  else begin
   if(rv[chosen] && !qrr && !stop_new)begin locked<=1;locked_owner<=chosen;end
   if(rfire)begin locked<=0;next_r<=chosen==N-1?0:chosen+1'b1;ro[rrt]<=chosen;rrt<=rrt+1'b1;end
   if(stop_new)locked<=0;
   if(wfire)begin wo[wwt]<=chosen_w;wwt<=wwt+1'b1;end
   if(rpop)rh<=rh+1'b1;
   if(wpop)wh<=wh+1'b1;
  end
 end
endmodule
