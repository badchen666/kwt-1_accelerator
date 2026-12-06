// Share physical wide port0 between host publication and the original AI
// read/write command. Four ownership bits reuse its four response credits.
// The second physical wide port is reserved for independent AI X reads.
module kwt_host_dma_mux(
 input clk,rst_n,
 input ai_valid,output ai_ready,input ai_read,input [31:0] ai_addr,ai_mask,input [255:0] ai_data,
 output ai_rsp_valid,input ai_rsp_ready,output [255:0] ai_rsp_data,output ai_rsp_error,
 input host_valid,output host_ready,input [31:0] host_addr,input [255:0] host_data,
 output host_rsp_valid,input host_rsp_ready,output host_rsp_error,
 output req_valid,input req_ready,output req_read,output [31:0] req_addr,req_mask,output [255:0] req_data,
 input rsp_valid,output rsp_ready,input [255:0] rsp_data,input rsp_error
);
 reg [3:0] host_owner;reg [1:0] head,tail;reg [2:0] used;
 reg favor_host,locked,locked_host;
 wire choose_host=locked?locked_host:host_valid && (!ai_valid || favor_host);
 assign req_valid=used<4 && (choose_host?host_valid:ai_valid);
 assign req_read=!choose_host && ai_read;
 assign req_addr=choose_host?host_addr:ai_addr;
 assign req_mask=choose_host?32'hffffffff:ai_mask;
 assign req_data=choose_host?host_data:ai_data;
 assign ai_ready=used<4 && !choose_host && req_ready;
 assign host_ready=used<4 && choose_host && req_ready;
 assign ai_rsp_valid=rsp_valid && used!=0 && !host_owner[head];
 assign host_rsp_valid=rsp_valid && used!=0 && host_owner[head];
 assign ai_rsp_data=rsp_data;assign ai_rsp_error=rsp_error;assign host_rsp_error=rsp_error;
 assign rsp_ready=used!=0 && (host_owner[head]?host_rsp_ready:ai_rsp_ready);
 wire fire=req_valid && req_ready,pop=rsp_valid && rsp_ready;
 always @(posedge clk)begin
  if(!rst_n)begin head<=0;tail<=0;used<=0;host_owner<=0;favor_host<=1;locked<=0;locked_host<=0;end
  else begin
   case({fire,pop})2'b10:used<=used+1'b1;2'b01:used<=used-1'b1;default:;endcase
   if(req_valid && !req_ready)begin locked<=1;locked_host<=choose_host;end
   if(fire)begin host_owner[tail]<=choose_host;tail<=tail+1'b1;favor_host<=!choose_host;locked<=0;end
   if(pop)head<=head+1'b1;
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(used>4 || (rsp_valid && used==0))$fatal(1,"host/AI ownership credit fault");
  if(ai_ready && host_ready)$fatal(1,"one physical port accepted two commands");
 end
`endif
endmodule
