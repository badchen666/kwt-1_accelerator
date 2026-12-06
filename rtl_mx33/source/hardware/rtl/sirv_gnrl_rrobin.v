// Complete the previously unused native round-robin dependency.
// A selected request remains locked through downstream command backpressure.
module sirv_gnrl_rrobin #(parameter ARBT_NUM=4)(
 input [ARBT_NUM-1:0] req_vec,output reg [ARBT_NUM-1:0] grt_vec,
 input arbt_ena,clk,rst_n
);
 localparam PW=$clog2(ARBT_NUM);
`ifndef SYNTHESIS
 initial if(ARBT_NUM!=4)$fatal(1,"This platform freezes a four-master System Bus arbiter");
`endif
 reg [PW-1:0] turn,held;reg locked;
 reg [PW-1:0] selected;reg found;reg [PW-1:0] candidate;
 always @* begin
  grt_vec=0;selected=held;found=0;candidate=0;
  if(locked)begin grt_vec[held]=req_vec[held];found=req_vec[held];end
  else for(integer k=0;k<ARBT_NUM;k=k+1)begin
   candidate=turn+PW'(k); // Exact modulo-four ring; unsigned index stays in 0..3.
   if(!found && req_vec[candidate])begin selected=PW'(candidate);grt_vec[candidate]=1;found=1;end
  end
 end
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin turn<=0;held<=0;locked<=0;end
  else if(arbt_ena)begin turn<=selected==ARBT_NUM-1?PW'(0):selected+1'b1;locked<=0;end
  else if(found && !locked)begin held<=selected;locked<=1;end
 end
endmodule
