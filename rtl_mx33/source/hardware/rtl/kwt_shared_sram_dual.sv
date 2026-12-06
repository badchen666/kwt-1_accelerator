// Candidate for attention_parallel_steps_20261109 Step 1.
// Two independent 256-bit masters, CPU 32-bit access, single-port banks.
// Reuses eight 256-bit response slots: four ordered credits per master.
// stop_new cancels only unaccepted commands; accepted commands must drain.
module kwt_shared_sram_dual #(parameter BANKS=16,XOR_MAP=0)(
 input clk,rst_n,input [1:0] stop_new,
 input [1:0] req_valid,output reg [1:0] req_ready,input [1:0] req_read,
 input [31:0] req_addr[0:1],input [255:0] req_wdata[0:1],input [31:0] req_wmask[0:1],
 output [1:0] rsp_valid,input [1:0] rsp_ready,
 output [255:0] rsp_data[0:1],output [1:0] rsp_error,
 output [3:0] outstanding,
 input cpu_valid,output reg cpu_ready,input cpu_read,
 input [31:0] cpu_addr,cpu_wdata,input [3:0] cpu_wmask,
 output cpu_rsp_valid,input cpu_rsp_ready,
 output reg [31:0] cpu_rsp_data,output reg cpu_rsp_error
);
 localparam BW=$clog2(BANKS);
 reg [2:0] used[0:1];reg [1:0] head[0:1],tail[0:1];
 reg cpu_pending,cpu_returned;
 reg [1:0] turn[0:BANKS-1];
 wire [2:0] legal,want,fire;
 wire [BW-1:0] bank[0:2];
 assign legal[0]=req_addr[0][31:19]==13'h1400 && req_addr[0][4:0]==0;
 assign legal[1]=req_addr[1][31:19]==13'h1400 && req_addr[1][4:0]==0;
 assign legal[2]=cpu_addr[31:19]==13'h1400 && cpu_addr[1:0]==0;
 // The fixed XOR candidate is the formula already specified in plan.md:123.
 function automatic [BW-1:0] bank_of(input [31:0] address);
  bank_of=XOR_MAP?BW'(address[8:5]^address[12:9]^address[16:13]^{2'b0,address[18:17]}):address[5+:BW];
 endfunction
 assign bank[0]=bank_of(req_addr[0]);
 assign bank[1]=bank_of(req_addr[1]);
 assign bank[2]=bank_of(cpu_addr);
 assign want[0]=req_valid[0] && used[0]<4 && !stop_new[0];
 assign want[1]=req_valid[1] && used[1]<4 && !stop_new[1];
 assign want[2]=cpu_valid && !cpu_pending;
 reg [2:0] grant;
 integer candidate;
 reg selected;
 always @* begin
  grant=want & ~legal;
  candidate=0;selected=0;
  for(integer b=0;b<BANKS;b=b+1)begin
   selected=0;
   for(integer rank=0;rank<3;rank=rank+1)begin
    candidate=(int'(turn[b])+rank)%3;
    if(!selected && want[candidate] && legal[candidate] && bank[candidate]==b)begin
     grant[candidate]=1;selected=1;
    end
   end
  end
  req_ready[0]=used[0]<4 && !stop_new[0] && (!req_valid[0] || grant[0]);
  req_ready[1]=used[1]<4 && !stop_new[1] && (!req_valid[1] || grant[1]);
  cpu_ready=!cpu_pending && (!cpu_valid || grant[2]);
 end
 assign fire={cpu_valid && cpu_ready,req_valid & req_ready};
 assign outstanding={1'b0,used[0]}+{1'b0,used[1]};
 assign cpu_rsp_valid=cpu_pending && cpu_returned;
 wire [255:0] q[0:BANKS-1];
 generate for(genvar b=0;b<BANKS;b=b+1)begin: banks
  wire f0=fire[0] && legal[0] && bank[0]==b;
  wire f1=fire[1] && legal[1] && bank[1]==b;
  wire fc=fire[2] && legal[2] && bank[2]==b;
  wire enable=f0 || f1 || fc;
  wire read=f0?req_read[0]:f1?req_read[1]:cpu_read;
  wire [31:0] address=f0?req_addr[0]:f1?req_addr[1]:cpu_addr;
  wire [255:0] data=f0?req_wdata[0]:f1?req_wdata[1]:({224'b0,cpu_wdata} << (cpu_addr[4:2]*32));
  wire [31:0] bytes=f0?req_wmask[0]:f1?req_wmask[1]:({28'b0,cpu_wmask} << (cpu_addr[4:2]*4));
  if(BANKS==16)begin: small_macros
   for(genvar l=0;l<16;l=l+1)begin: lanes
    wire [15:0] mask;
    for(genvar k=0;k<16;k=k+1)assign mask[k]=!bytes[l*2+k/8];
    RAMSP1024X16 ram(.Q(q[b][l*16+:16]),.CLK(clk),.CEN(!enable),
     .A(address[18:9]),.D(data[l*16+:16]),.GWEN(read),.WEN(mask),
     .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
   end
  end else begin: large_macros
   for(genvar l=0;l<4;l=l+1)begin: lanes
    wire [63:0] mask;
    for(genvar k=0;k<64;k=k+1)assign mask[k]=!bytes[l*8+k/8];
    RAMSP4KX64 ram(.Q(q[b][l*64+:64]),.CLK(clk),.CEN(!enable),
     .A(address[18:7]),.D(data[l*64+:64]),.GWEN(read),.WEN(mask),
     .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
   end
  end
  always @(posedge clk or negedge rst_n)
   if(!rst_n)turn[b]<=0;
   else if(fc)turn[b]<=0;
   else if(f0)turn[b]<=1;
   else if(f1)turn[b]<=2;
`ifndef SYNTHESIS
  always @(posedge clk)if(rst_n && ((f0 && f1) || (f0 && fc) || (f1 && fc)))
   $fatal(1,"single-port bank collision");
`endif
 end endgenerate
 reg [1:0] pipe_valid,pipe_read,pipe_error;
 reg [BW-1:0] pipe_bank[0:1];reg [1:0] pipe_slot[0:1];
 reg cpu_pipe,cpu_pipe_read,cpu_pipe_error;
 reg [BW-1:0] cpu_pipe_bank;reg [2:0] cpu_pipe_word;
 generate for(genvar p=0;p<2;p=p+1)begin: ports
  // Each process owns exactly four original response slots. Local indexing
  // also makes this ownership explicit to the2018 synthesis frontend.
  reg [3:0] returned,response_error;
  reg [255:0] response_data[0:3];
  wire [1:0] first=head[p],last=tail[p];
  wire pop=rsp_valid[p] && rsp_ready[p];
  assign rsp_valid[p]=used[p]!=0 && returned[first];
  assign rsp_data[p]=response_data[first];assign rsp_error[p]=response_error[first];
  always @(posedge clk or negedge rst_n)begin
   if(!rst_n)begin
    used[p]<=0;head[p]<=0;tail[p]<=0;pipe_valid[p]<=0;
    for(integer s=0;s<4;s=s+1)begin returned[s]<=0;response_error[s]<=0;end
   end else begin
    case({fire[p],pop})
     2'b10:used[p]<=used[p]+1'b1;
     2'b01:used[p]<=used[p]-1'b1;
     default:;
    endcase
    if(pop)begin returned[first]<=0;head[p]<=head[p]+1'b1;end
    if(fire[p])begin returned[last]<=0;tail[p]<=tail[p]+1'b1;end
    pipe_valid[p]<=fire[p];
    if(fire[p])begin pipe_read[p]<=req_read[p];pipe_error[p]<=!legal[p];pipe_bank[p]<=bank[p];pipe_slot[p]<=tail[p];end
    if(pipe_valid[p])begin
     response_data[pipe_slot[p]]<=pipe_read[p] && !pipe_error[p]?q[pipe_bank[p]]:256'b0;
     response_error[pipe_slot[p]]<=pipe_error[p];returned[pipe_slot[p]]<=1;
    end
   end
  end
 end endgenerate
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin
   cpu_pending<=0;cpu_returned<=0;cpu_rsp_data<=0;cpu_rsp_error<=0;cpu_pipe<=0;
  end else begin
   if(cpu_rsp_valid && cpu_rsp_ready)begin cpu_pending<=0;cpu_returned<=0;end
   if(fire[2])begin cpu_pending<=1;cpu_returned<=0;end
   cpu_pipe<=fire[2];
   if(fire[2])begin cpu_pipe_read<=cpu_read;cpu_pipe_error<=!legal[2];cpu_pipe_bank<=bank[2];cpu_pipe_word<=cpu_addr[4:2];end
   if(cpu_pipe)begin
    cpu_rsp_data<=cpu_pipe_read && !cpu_pipe_error?32'(q[cpu_pipe_bank] >> (cpu_pipe_word*32)):32'b0;
    cpu_rsp_error<=cpu_pipe_error;cpu_returned<=1;
   end
  end
 end
`ifndef SYNTHESIS
 initial if(BANKS!=4 && BANKS!=16)$fatal(1,"BANKS must be 4 or 16");
 initial if(XOR_MAP && BANKS!=16)$fatal(1,"fixed XOR candidate requires 16 banks");
 always @(posedge clk)if(rst_n && (used[0]>4 || used[1]>4 || outstanding>8))$fatal(1,"credit overflow");
`endif
endmodule
