// S1 descriptor DMA copy engine. NICE submission retires before background work.
// Version-1 descriptor: magic, operation=1, src, dst, bytes, tag, reserved[10].
// Aligned copies use eight shared read/write credits and eight write-data slots.
module kwt_nice_dma(
`ifdef KWT_H16_SYSTEM
 output compute_valid,input compute_ready,output [511:0] compute_descriptor,
 input compute_done,input [7:0] compute_error,output reg compute_cancel,output compute_owner,
`endif
 input clk,rst_n,
 input nice_req_valid,output nice_req_ready,
 input [31:0] nice_req_inst,nice_req_rs1,nice_req_rs2,
 output reg nice_rsp_valid,input nice_rsp_ready,
 output reg [31:0] nice_rsp_data,output reg nice_rsp_error,
 output reg dma_valid,input dma_ready,output reg dma_read,
 output reg [31:0] dma_addr,output reg [255:0] dma_wdata,
 output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error,
 output busy,output reg done,output reg [7:0] error_code,
 output reg [31:0] task_tag,output reg [31:0] cycles
);
 localparam IDLE=0,DESC0=1,DESC0_WAIT=2,DESC1=3,DESC1_WAIT=4,CHECK=5,COPY=6,DRAIN=7;
 reg [3:0] state;
 reg [255:0] desc0,desc1;
`ifdef KWT_H16_SYSTEM
 localparam COMPUTE_CMD=8,COMPUTE_WAIT=9;
 assign compute_valid=state==COMPUTE_CMD;
 assign compute_owner=state==COMPUTE_CMD || state==COMPUTE_WAIT;
 assign compute_descriptor={desc1,desc0};
`endif
 reg [31:0] descriptor,source,destination,read_index,write_index,total;
 reg [255:0] write_data[0:7];reg [2:0] wh,wt;
 reg [3:0] queued,reserved,inflight;
 reg [7:0] request_read;reg [2:0] rh,rt;
 wire fire=dma_valid && dma_ready;
 wire pop=dma_rsp_valid && dma_rsp_ready;
 wire read_return=pop && state==COPY && request_read[rh];
 wire write_issue=fire && state==COPY && !dma_read;
 wire read_issue=fire && state==COPY && dma_read;
 wire instruction=nice_req_inst[6:0]==7'h7b && nice_req_inst[14:12]==7;
 wire submit=instruction && nice_req_inst[31:25]==7'h20;
 wire query=instruction && nice_req_inst[31:25]==7'h21;
 wire cancel=instruction && nice_req_inst[31:25]==7'h22;
 wire request=nice_req_valid && nice_req_ready;
 wire abort_request=request && cancel && busy;
 assign busy=state!=IDLE;
 assign nice_req_ready=!nice_rsp_valid || nice_rsp_ready;
 assign dma_rsp_ready=1'b1;
 assign dma_wmask=32'hffffffff;
 function legal_range(input [31:0] address,input [31:0] length);
  // 33-bit addition prevents wraparound from accepting a forged range.
  reg [32:0] ending;
  begin ending={1'b0,address}+{1'b0,length};
   legal_range=address[4:0]==0 && address>=32'ha0000000 && length!=0 && length[4:0]==0 && ending<=33'ha0080000;
  end
 endfunction
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin
   state<=IDLE;done<=0;error_code<=0;nice_rsp_valid<=0;nice_rsp_data<=0;nice_rsp_error<=0;
   dma_valid<=0;dma_read<=1;dma_addr<=0;dma_wdata<=0;
   queued<=0;reserved<=0;inflight<=0;wh<=0;wt<=0;rh<=0;rt<=0;request_read<=0;
   cycles<=0;task_tag<=0;descriptor<=0;source<=0;destination<=0;read_index<=0;write_index<=0;total<=0;
`ifdef KWT_H16_SYSTEM
   compute_cancel<=0;
`endif
  end else begin
   if(busy)cycles<=cycles+1'b1;
`ifdef KWT_H16_SYSTEM
`ifdef KWT_BCR0
   // The CPU must stop publication before the compute client can return its
   // cancelled slot credits. Expose the error while retaining DMA ownership.
   if(state==COMPUTE_WAIT && compute_error!=0)error_code<=compute_error;
`endif
`endif
   if(nice_rsp_valid && nice_rsp_ready)nice_rsp_valid<=0;
   if(request)begin
    nice_rsp_valid<=1;nice_rsp_error<=!(submit || query || cancel);
    nice_rsp_data<=32'hffffffff;
    if(query || cancel)nice_rsp_data<={16'b0,error_code,5'b0,error_code!=0,done,busy};
    if(submit)begin
     if(busy)nice_rsp_data<=1;
     else if(!legal_range(nice_req_rs1,64))nice_rsp_data<=2;
     else begin
      nice_rsp_data<=0;state<=DESC0;descriptor<=nice_req_rs1;
      done<=0;error_code<=0;cycles<=0;queued<=0;reserved<=0;inflight<=0;
      wh<=0;wt<=0;rh<=0;rt<=0;read_index<=0;write_index<=0;task_tag<=nice_req_rs2;
`ifdef KWT_H16_SYSTEM
      compute_cancel<=0;
`endif
     end
    end
   end
   if(fire)dma_valid<=0;
   case({fire,pop})
    2'b10:inflight<=inflight+1'b1;
    2'b01:inflight<=inflight-1'b1;
    default:;
   endcase
   if(fire)begin request_read[rt]<=dma_read;rt<=rt+1'b1;end
   if(pop)rh<=rh+1'b1;
   case({read_return,write_issue})
    2'b10:queued<=queued+1'b1;
    2'b01:queued<=queued-1'b1;
    default:;
   endcase
   case({read_issue,write_issue})
    2'b10:reserved<=reserved+1'b1;
    2'b01:reserved<=reserved-1'b1;
    default:;
   endcase
   if(read_return)begin write_data[wt]<=dma_rsp_data;wt<=wt+1'b1;end
   if(write_issue)begin wh<=wh+1'b1;write_index<=write_index+1'b1;end
   if(read_issue)read_index<=read_index+1'b1;
   case(state)
    DESC0:if(!dma_valid)begin dma_valid<=1;dma_read<=1;dma_addr<=descriptor;state<=DESC0_WAIT;end
    DESC0_WAIT:if(pop)begin desc0<=dma_rsp_data;state<=DESC1;end
    DESC1:if(!dma_valid)begin dma_valid<=1;dma_read<=1;dma_addr<=descriptor+32;state<=DESC1_WAIT;end
    DESC1_WAIT:if(pop)begin desc1<=dma_rsp_data;state<=CHECK;end
    CHECK:begin
     source<=desc0[95:64];destination<=desc0[127:96];total<=desc0[159:128]>>5;
     task_tag<=desc0[191:160];
`ifdef KWT_H16_SYSTEM
`ifdef KWT_LAYER_SYSTEM
     if(desc0[31:0]==32'h4b575431 && desc0[63:32]==3)state<=COMPUTE_CMD;
`else
     if(desc0[31:0]==32'h4b575431 && desc0[63:32]==2)state<=COMPUTE_CMD;
`endif
     else
`endif
     if(desc0[31:0]!=32'h4b575431 || desc0[63:32]!=1 || desc0[255:192]!=0 || desc1!=0 ||
`ifdef KWT_LAYER_SYSTEM
        1'b1 ||
`endif
        !legal_range(desc0[95:64],desc0[159:128]) || !legal_range(desc0[127:96],desc0[159:128]))begin
      error_code<=3;state<=DRAIN;
     end else if(!(({1'b0,desc0[95:64]}+{1'b0,desc0[159:128]})<={1'b0,desc0[127:96]} ||
                  ({1'b0,desc0[127:96]}+{1'b0,desc0[159:128]})<={1'b0,desc0[95:64]}))begin
      error_code<=4;state<=DRAIN;
     end else state<=COPY;
    end
    COPY:begin
     // A held valid request is immutable until accepted, including on errors.
     if((!dma_valid || fire) && inflight+fire-pop<8 && !abort_request && !(pop && dma_rsp_error))begin
      if(queued+read_return>write_issue)begin
       dma_valid<=1;dma_read<=0;dma_addr<=destination+((write_index+write_issue)<<5);
       if(queued>write_issue)dma_wdata<=write_data[(wh+write_issue)&3'h7];
       else dma_wdata<=dma_rsp_data;
      end else if(read_index+read_issue<total && reserved+read_issue-write_issue<8)begin
       dma_valid<=1;dma_read<=1;dma_addr<=source+((read_index+read_issue)<<5);dma_wdata<=0;
      end
     end
     if(write_index==total && inflight==0 && !dma_valid)state<=DRAIN;
    end
    DRAIN:if(inflight==0 && !dma_valid)begin
     done<=1;state<=IDLE;queued<=0;reserved<=0;
    end
`ifdef KWT_H16_SYSTEM
    COMPUTE_CMD:if(compute_valid && compute_ready)state<=COMPUTE_WAIT;
    COMPUTE_WAIT:if(compute_done)begin error_code<=compute_error;state<=DRAIN;end
`endif
    default:;
   endcase
   if((pop && dma_rsp_error) || abort_request)begin
`ifdef KWT_H16_SYSTEM
    if(abort_request && compute_owner)begin compute_cancel<=1;error_code<=8;end
    else
`endif
    begin
    error_code<=abort_request?8'd8:8'd5;state<=DRAIN;
    end
   end
  end
 end
endmodule
