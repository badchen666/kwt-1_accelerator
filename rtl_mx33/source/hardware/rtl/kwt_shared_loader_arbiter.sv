// Optional direct shared-SRAM loader. Two masters share the existing 32-B
// fabric port and its eight ordered credits; this adds no SRAM read port.
module kwt_shared_loader_arbiter(
 input clk,rst_n,
 input a_valid,output a_ready,input a_read,input [31:0] a_addr,
 input [255:0] a_wdata,input [31:0] a_wmask,
 output a_rsp_valid,input a_rsp_ready,output [255:0] a_rsp_data,output a_rsp_error,
 input h_valid,output h_ready,input [31:0] h_addr,input [255:0] h_wdata,
 output h_rsp_valid,input h_rsp_ready,output h_rsp_error,
 output m_valid,input m_ready,output m_read,output [31:0] m_addr,
 output [255:0] m_wdata,output [31:0] m_wmask,
 input m_rsp_valid,output m_rsp_ready,input [255:0] m_rsp_data,input m_rsp_error,
 output [3:0] outstanding
);
 reg [7:0] owners;
 reg [2:0] head,tail;
 reg [3:0] used;
 reg favor_host,locked,locked_host;
 wire choose_host=locked?locked_host:(h_valid && (!a_valid || favor_host));
 assign m_valid=used<8 && (choose_host?h_valid:a_valid);
 assign m_read=choose_host?1'b0:a_read;
 assign m_addr=choose_host?h_addr:a_addr;
 assign m_wdata=choose_host?h_wdata:a_wdata;
 assign m_wmask=choose_host?32'hffffffff:a_wmask;
 assign a_ready=m_ready && used<8 && !choose_host;
 assign h_ready=m_ready && used<8 && choose_host;
 assign a_rsp_valid=m_rsp_valid && used!=0 && !owners[head];
 assign h_rsp_valid=m_rsp_valid && used!=0 && owners[head];
 assign a_rsp_data=m_rsp_data;
 assign a_rsp_error=m_rsp_error;
 assign h_rsp_error=m_rsp_error;
 assign m_rsp_ready=used!=0 && (owners[head]?h_rsp_ready:a_rsp_ready);
 assign outstanding=used;
 wire push=m_valid && m_ready,pop=m_rsp_valid && m_rsp_ready;
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin owners<=0;head<=0;tail<=0;used<=0;favor_host<=0;locked<=0;locked_host<=0;end
  else begin
   case({push,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)head<=head+1'b1;
   if(m_valid && !m_ready)begin locked<=1;locked_host<=choose_host;end
   if(push)begin owners[tail]<=choose_host;tail<=tail+1'b1;favor_host<=!choose_host;locked<=0;end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(used>8 || (m_rsp_valid && used==0))$fatal(1,"direct loader response ownership/credit fault");
 end
`endif
endmodule
