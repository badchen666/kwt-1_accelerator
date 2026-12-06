// Same X2 + H4 SRAM payload and same two return slots per consumer as frozen
// E. H rows0/1 modulo4 use H4; rows2/3 reuse their consumed X slot. Keeping
// reuse at the end of each four-row FF1 group prevents raw-X prefetch deadlock.
// Return queues belong to X/H consumers rather than physical SRAMs; a
// blocked X response cannot pin an H response behind it.
module kwt_leased_xh_rings(
 input clk,rst_n,
 input x_alloc_valid,output x_alloc_ready,input [3:0] x_alloc_slot,input [31:0] x_alloc_tag,
 input x_write_valid,output x_write_ready,input [3:0] x_write_slot,input [31:0] x_write_tag,x_write_data,
 input h_alloc_valid,output h_alloc_ready,input [31:0] h_alloc_tag,
 input h_write_valid,output h_write_ready,input [31:0] h_write_tag,h_write_data,
 input [1:0] r_valid,output [1:0] r_ready,input [3:0] r_slot[0:1],input [31:0] r_tag[0:1],
 output [1:0] m_valid,input [1:0] m_ready,output [31:0] m_data[0:1],m_tag[0:1],output [1:0] m_last,
 output [15:0] x_owned,x_full,output [3:0] h_owned,h_full,output [15:0] h_lease,output fault
);
 reg [1:0] xo,xf,lease;reg [3:0] ho,hf;
 reg [31:0] xtag[0:1],htag[0:3];reg [6:0] xwritten[0:1],xissued[0:1],hwritten[0:3],hissued[0:3];
 assign h_owned=ho;assign h_full=hf;
 generate for(genvar logical_slot=0;logical_slot<16;logical_slot=logical_slot+1)begin: logical_x_slots
  localparam PHYSICAL=logical_slot%2;
  assign x_owned[logical_slot]=xo[PHYSICAL] && xtag[PHYSICAL][12:9]==logical_slot;
  assign x_full[logical_slot]=xf[PHYSICAL] && xtag[PHYSICAL][12:9]==logical_slot;
  assign h_lease[logical_slot]=lease[PHYSICAL] && xtag[PHYSICAL][12:9]==logical_slot;
 end endgenerate
 wire small_alloc=!h_alloc_tag[10],small_write=!h_write_tag[10],small_read=!r_tag[1][10];
 wire h_alloc_xslot=h_alloc_tag[9],h_write_xslot=h_write_tag[9];
 wire [1:0] h_alloc_hslot={h_alloc_tag[11],h_alloc_tag[9]},h_write_hslot={h_write_tag[11],h_write_tag[9]},h_read_hslot={r_tag[1][11],r_tag[1][9]};
 wire [31:0] h_alloc_xtag={h_alloc_tag[31:20],4'h1,h_alloc_tag[15:0]};
 wire [31:0] h_write_xtag={h_write_tag[31:20],4'h1,h_write_tag[15:0]};
 wire [31:0] h_read_xtag={r_tag[1][31:20],4'h1,r_tag[1][15:0]};
 wire h_alloc_xeligible=h_alloc_valid && !small_alloc && lease[h_alloc_xslot] && !xo[h_alloc_xslot];
 assign x_alloc_ready=!xo[x_alloc_slot[0]] && !lease[x_alloc_slot[0]] && !h_alloc_xeligible;
 assign h_alloc_ready=small_alloc?!ho[h_alloc_hslot]:lease[h_alloc_xslot] && !xo[h_alloc_xslot];
 wire xa=x_alloc_valid && x_alloc_ready,ha=h_alloc_valid && h_alloc_ready;

 reg [1:0] used[0:1],complete[0:1],last[0:1];reg [1:0] head,tail,pending,pending_slot,pending_source;
 reg [31:0] results[0:1][0:1],result_tags[0:1][0:1];reg [3:0] result_slots[0:1][0:1];
 wire [1:0] pop=m_valid & m_ready;
 generate for(genvar c=0;c<2;c=c+1)begin: return_queues
  assign m_valid[c]=used[c]!=0 && complete[c][head[c]];
  assign m_data[c]=results[c][head[c]];
  assign m_tag[c]=c==0?result_tags[c][head[c]]:{result_tags[c][head[c]][31:20],4'b0,result_tags[c][head[c]][15:0]};
  assign m_last[c]=last[c][head[c]];
 end endgenerate
 wire [1:0] credit={used[1]<2 || pop[1],used[0]<2 || pop[0]};
 wire x_read0=r_valid[0] && credit[0] && xo[r_slot[0][0]] && xf[r_slot[0][0]] && xtag[r_slot[0][0]]==r_tag[0] && xissued[r_slot[0][0]]<64;
 wire x_read1=r_valid[1] && credit[1] && !small_read && xo[r_slot[1][0]] && xf[r_slot[1][0]] && xtag[r_slot[1][0]]==h_read_xtag && xissued[r_slot[1][0]]<64;
 wire h_read1=r_valid[1] && credit[1] && small_read && ho[h_read_hslot] && hf[h_read_hslot] && htag[h_read_hslot]==r_tag[1] && hissued[h_read_hslot]<64;
 reg favor_h_read,favor_x_read_port,favor_h_read_port;
 wire select_h_read=x_read1 && (!x_read0 || favor_h_read);
 wire x_read_want=x_read0 || x_read1;
 wire x_rslot=select_h_read?r_slot[1][0]:r_slot[0][0];
 wire [31:0] x_rtag=select_h_read?h_read_xtag:r_tag[0];
 wire xw_legal=xo[x_write_slot[0]] && xtag[x_write_slot[0]]==x_write_tag && xwritten[x_write_slot[0]]<64;
 wire hxw_legal=xo[h_write_xslot] && xtag[h_write_xslot]==h_write_xtag && xwritten[h_write_xslot]<64;
 wire hhw_legal=ho[h_write_hslot] && htag[h_write_hslot]==h_write_tag && hwritten[h_write_hslot]<64;
 wire hx_write=h_write_valid && !small_write && hxw_legal;
 wire x_write_want=hx_write || (x_write_valid && xw_legal);
 wire x_wslot=hx_write?h_write_xslot:x_write_slot[0];
 wire [31:0] x_wdata=hx_write?h_write_data:x_write_data;
 wire h_write_want=h_write_valid && small_write && hhw_legal;
 wire x_read_fire=rst_n && x_read_want && (!x_write_want || favor_x_read_port);
 wire x_write_fire=rst_n && x_write_want && (!x_read_want || !favor_x_read_port);
 wire h_read_fire=rst_n && h_read1 && (!h_write_want || favor_h_read_port);
 wire h_write_fire=rst_n && h_write_want && (!h_read1 || !favor_h_read_port);
 assign x_write_ready=rst_n && xw_legal && !hx_write && (!x_read_want || !favor_x_read_port);
 assign h_write_ready=rst_n && (small_write?(hhw_legal && (!h_read1 || !favor_h_read_port)):
                                             (hxw_legal && (!x_read_want || !favor_x_read_port)));
 assign r_ready[0]=x_read_fire && !select_h_read;
 assign r_ready[1]=small_read?h_read_fire:x_read_fire && select_h_read;
 wire [1:0] read_fire=r_ready & r_valid;
 wire [31:0] x_read_data,h_read_data;
 pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.DUAL_PORT(0)) x_storage(
  .clk(clk),.read_en(x_read_fire),.read_address({x_rslot,xissued[x_rslot][5:0]}),.read_data(x_read_data),
  .write_en(x_write_fire),.write_address({x_wslot,xwritten[x_wslot][5:0]}),.write_data(x_wdata),.write_mask(32'hffffffff));
 pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(256),.DUAL_PORT(0)) h_storage(
  .clk(clk),.read_en(h_read_fire),.read_address({h_read_hslot,hissued[h_read_hslot][5:0]}),.read_data(h_read_data),
  .write_en(h_write_fire),.write_address({h_write_hslot,hwritten[h_write_hslot][5:0]}),.write_data(h_write_data),.write_mask(32'hffffffff));
 assign fault=rst_n && ((x_write_valid && !xw_legal) || (h_write_valid && !(small_write?hhw_legal:hxw_legal)));
 always @(posedge clk)begin
  if(!rst_n)begin
   xo<=0;xf<=0;ho<=0;hf<=0;lease<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;pending_source<=0;
   favor_h_read<=0;favor_x_read_port<=0;favor_h_read_port<=0;
   for(integer c=0;c<2;c=c+1)begin used[c]<=0;complete[c]<=0;last[c]<=0;end
  end else begin
   if(xa)begin xo[x_alloc_slot[0]]<=1;xf[x_alloc_slot[0]]<=0;xtag[x_alloc_slot[0]]<=x_alloc_tag;xwritten[x_alloc_slot[0]]<=0;xissued[x_alloc_slot[0]]<=0;end
   if(ha)begin
    if(small_alloc)begin ho[h_alloc_hslot]<=1;hf[h_alloc_hslot]<=0;htag[h_alloc_hslot]<=h_alloc_tag;hwritten[h_alloc_hslot]<=0;hissued[h_alloc_hslot]<=0;end
    else begin xo[h_alloc_xslot]<=1;xf[h_alloc_xslot]<=0;xtag[h_alloc_xslot]<=h_alloc_xtag;xwritten[h_alloc_xslot]<=0;xissued[h_alloc_xslot]<=0;end
   end
   if(x_write_fire)begin xwritten[x_wslot]<=xwritten[x_wslot]+1'b1;if(xwritten[x_wslot]==63)xf[x_wslot]<=1;end
   if(h_write_fire)begin hwritten[h_write_hslot]<=hwritten[h_write_hslot]+1'b1;if(hwritten[h_write_hslot]==63)hf[h_write_hslot]<=1;end
   if(x_read_fire)begin xissued[x_rslot]<=xissued[x_rslot]+1'b1;favor_h_read<=!select_h_read;end
   if(h_read_fire)hissued[h_read_hslot]<=hissued[h_read_hslot]+1'b1;
   if(x_read_want && x_write_want)favor_x_read_port<=x_write_fire;
   if(h_read1 && h_write_want)favor_h_read_port<=h_write_fire;
   for(integer c=0;c<2;c=c+1)begin
    case({read_fire[c],pop[c]})2'b10:used[c]<=used[c]+1'b1;2'b01:used[c]<=used[c]-1'b1;default:;endcase
    if(pop[c])begin
     complete[c][head[c]]<=0;head[c]<=!head[c];
     if(last[c][head[c]])begin
      if(c==0)begin
       xo[result_slots[c][head[c]]]<=0;xf[result_slots[c][head[c]]]<=0;
       if(result_tags[c][head[c]][10])lease[result_slots[c][head[c]]]<=1;
      end else if(!result_tags[c][head[c]][10])begin ho[result_slots[c][head[c]][1:0]]<=0;hf[result_slots[c][head[c]][1:0]]<=0;end
      else begin xo[result_slots[c][head[c]]]<=0;xf[result_slots[c][head[c]]]<=0;lease[result_slots[c][head[c]]]<=0;end
     end
    end
    pending[c]<=read_fire[c];
    if(read_fire[c])begin
     result_tags[c][tail[c]]<=c==0?r_tag[0]:small_read?r_tag[1]:h_read_xtag;
     result_slots[c][tail[c]]<=c==1 && small_read?{2'b0,h_read_hslot}:{3'b0,r_slot[c][0]};
     last[c][tail[c]]<=c==1 && small_read?hissued[h_read_hslot]==63:xissued[r_slot[c][0]]==63;
     complete[c][tail[c]]<=0;pending_slot[c]<=tail[c];pending_source[c]<=c==1 && small_read;tail[c]<=!tail[c];
    end
    if(pending[c])begin results[c][pending_slot[c]]<=pending_source[c]?h_read_data:x_read_data;complete[c][pending_slot[c]]<=1;end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if((x_read_fire && x_write_fire) || (h_read_fire && h_write_fire))$fatal(1,"leased ring single-port conflict");
  if(xa && lease[x_alloc_slot[0]])$fatal(1,"raw X reclaimed a live H lease");
  if(ha && !small_alloc && !lease[h_alloc_xslot])$fatal(1,"H overwrote X before final original residual consumption");
  for(integer c=0;c<2;c=c+1)if(used[c]>2)$fatal(1,"leased ring return credits exceeded");
 end
`endif
endmodule
