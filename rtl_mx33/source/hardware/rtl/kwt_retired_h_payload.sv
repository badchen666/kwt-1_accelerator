// H16 uses exactly original H4 SRAM, retired Score SRAM/return slots and
// padding in the five existing FF1 TP128 banks. This module owns only the
// original H4 physical SRAM; other payloads remain in their original modules.
module kwt_retired_h_payload(
 input clk,rst_n,enable,input p_valid,p_write,output p_ready,
 input [9:0] p_address,input [31:0] p_wdata,output [31:0] p_rdata,
 output score_valid,score_write,output [2:0] score_bank,output [6:0] score_address,output [31:0] score_wdata,
 input score_ready,input [31:0] score_rdata,
 output score_tail_wvalid,score_tail_index,output [31:0] score_tail_wdata,
 input score_tail_ready,input [31:0] score_tail_data[0:1],
 output ff_valid,ff_write,output [2:0] ff_bank,output [6:0] ff_address,output [31:0] ff_wdata,
 input ff_ready,input [31:0] ff_rdata
);
 wire [1:0] kind=p_address<256?0:p_address<512?1:p_address<1022?2:3;
 wire [9:0] offset=p_address-10'd512;
 wire [2:0] target=offset<102?0:offset<204?1:offset<306?2:offset<408?3:4;
 assign p_ready=rst_n && enable && (kind==0?1'b1:kind==1?score_ready:kind==2?ff_ready:score_tail_ready);
 wire fire=p_valid && p_ready;
 assign score_valid=rst_n && enable && p_valid && kind==1;
 assign score_write=p_write;assign score_bank={2'b0,p_address[0]};
 assign score_address=7'((p_address-10'd256)>>1);assign score_wdata=p_wdata;
 assign ff_valid=rst_n && enable && p_valid && kind==2;
 assign ff_write=p_write;assign ff_bank=target;
 assign ff_address=7'(26+int'(offset)-int'(target)*102);assign ff_wdata=p_wdata;
 assign score_tail_wvalid=fire && p_write && kind==3;
 assign score_tail_index=p_address[0];assign score_tail_wdata=p_wdata;
 wire [31:0] native_rdata;
 pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(256),.ADDR_W(8),.DUAL_PORT(0)) original_H4(
  .clk(clk),.read_en(fire && !p_write && kind==0),.read_address(p_address[7:0]),.read_data(native_rdata),
  .write_en(fire && p_write && kind==0),.write_address(p_address[7:0]),.write_data(p_wdata),.write_mask(32'hffffffff));
 reg [1:0] saved_kind;reg saved_tail;
 always @(posedge clk)begin
  if(!rst_n)begin saved_kind<=0;saved_tail<=0;end
  else if(fire && !p_write)begin saved_kind<=kind;saved_tail<=p_address[0];end
 end
 assign p_rdata=saved_kind==0?native_rdata:saved_kind==1?score_rdata:saved_kind==2?ff_rdata:score_tail_data[saved_tail];
endmodule
