// Two logical H requests use existing physical ports. Native H4 is the same
// two128x32 SP banks; Score/FF1 retain their original TP read/write ports.
module kwt_retired_h_payload_dual(
 input clk,rst_n,enable,
 input r_valid,output r_ready,input [9:0] r_address,output [31:0] r_data,
 input w_valid,output w_ready,input [9:0] w_address,input [31:0] w_data,
 output score_rvalid,output [2:0] score_rbank,output [6:0] score_raddress,input score_rready,input [31:0] score_rdata,
 output score_wvalid,output [2:0] score_wbank,output [6:0] score_waddress,output [31:0] score_wdata,input score_wready,
 output score_tail_wvalid,score_tail_index,output [31:0] score_tail_wdata,input score_tail_ready,input [31:0] score_tail_data[0:1],
 output ff_rvalid,output [2:0] ff_rbank,output [6:0] ff_raddress,input ff_rready,input [31:0] ff_rdata,
 output ff_wvalid,output [2:0] ff_wbank,output [6:0] ff_waddress,output [31:0] ff_wdata,input ff_wready
);
 wire active=rst_n && enable;
 wire [1:0] rkind=r_address<256?0:r_address<512?1:r_address<1022?2:3;
 wire [1:0] wkind=w_address<256?0:w_address<512?1:w_address<1022?2:3;
 wire [9:0] roffset=r_address-10'd512,woffset=w_address-10'd512;
 function automatic [2:0] ff_target(input [9:0] offset);
  ff_target=offset<102?0:offset<204?1:offset<306?2:offset<408?3:4;
 endfunction
 wire native_collision=active && r_valid && w_valid && rkind==0 && wkind==0 && r_address[7]==w_address[7];
 reg favor_read;
 wire rf=r_valid && r_ready,wf=w_valid && w_ready;
 assign r_ready=active && (rkind==0?(!native_collision || favor_read):rkind==1?score_rready:rkind==2?ff_rready:score_tail_ready);
 assign w_ready=active && (wkind==0?(!native_collision || !favor_read):wkind==1?score_wready:wkind==2?ff_wready:score_tail_ready);
 always @(posedge clk)begin
  if(!rst_n)favor_read<=0;
  else if(native_collision && (rf || wf))favor_read<=wf;
 end
 assign score_rvalid=active && r_valid && rkind==1;assign score_rbank={2'b0,r_address[0]};assign score_raddress=7'((r_address-256)>>1);
 assign score_wvalid=active && w_valid && wkind==1;assign score_wbank={2'b0,w_address[0]};assign score_waddress=7'((w_address-256)>>1);assign score_wdata=w_data;
 assign ff_rvalid=active && r_valid && rkind==2;assign ff_rbank=ff_target(roffset);assign ff_raddress=7'(26+int'(roffset)-int'(ff_target(roffset))*102);
 assign ff_wvalid=active && w_valid && wkind==2;assign ff_wbank=ff_target(woffset);assign ff_waddress=7'(26+int'(woffset)-int'(ff_target(woffset))*102);assign ff_wdata=w_data;
 assign score_tail_wvalid=wf && wkind==3;assign score_tail_index=w_address[0];assign score_tail_wdata=w_data;
 wire [31:0] native_data[0:1];reg native_saved_bank;
 generate for(genvar b=0;b<2;b=b+1)begin: original_H4_banks
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.ADDR_W(7),.DUAL_PORT(0)) memory(
   .clk(clk),.read_en(rf && rkind==0 && r_address[7]==b),.read_address(r_address[6:0]),.read_data(native_data[b]),
   .write_en(wf && wkind==0 && w_address[7]==b),.write_address(w_address[6:0]),.write_data(w_data),.write_mask(32'hffffffff));
 end endgenerate
 reg [1:0] saved_kind;reg saved_tail;
 always @(posedge clk)begin
  if(!rst_n)begin saved_kind<=0;saved_tail<=0;native_saved_bank<=0;end
  else if(rf)begin saved_kind<=rkind;saved_tail<=r_address[0];if(rkind==0)native_saved_bank<=r_address[7];end
 end
 assign r_data=saved_kind==0?native_data[native_saved_bank]:saved_kind==1?score_rdata:saved_kind==2?ff_rdata:score_tail_data[saved_tail];
`ifndef SYNTHESIS
 always @(posedge clk)if(active)begin
  if(native_collision && rf && wf)$fatal(1,"H native SP bank accepted read and write together");
  if(rf && wf && r_address==w_address)$fatal(1,"H lease read/write alias");
 end
`endif
endmodule
