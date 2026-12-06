// One physical 1024x32 single-port ring, sixteen complete 64-word rows.
// Row ownership survives until the final returned word is consumed.
// Two reserved return slots sustain one read per available port cycle.
module kwt_leased_h_ring #(parameter WRITE_PRIORITY=0,RING_ROWS=16)(
output payload_valid,payload_write,input payload_ready,
 output [9:0] payload_address,output [31:0] payload_wdata,input [31:0] payload_rdata,
 input clk,rst_n,
 input alloc_valid,output alloc_ready,input [3:0] alloc_slot,input [31:0] alloc_tag,
 input w_valid,output w_ready,input [3:0] w_slot,input [31:0] w_tag,w_data,
 input r_valid,output r_ready,input [3:0] r_slot,input [31:0] r_tag,
 output m_valid,input m_ready,output [31:0] m_data,m_tag,output [3:0] m_slot,output m_last,
 output [15:0] owned_rows,full_rows,output [1:0] reserved,output fault
);
 localparam SLOT_BITS=$clog2(RING_ROWS);
 reg [RING_ROWS-1:0] owned,full;
 reg [31:0] tags[0:RING_ROWS-1];reg [6:0] written[0:RING_ROWS-1],read_issued[0:RING_ROWS-1];
 reg [1:0] used,complete;reg head,tail;
 reg [31:0] results[0:1],result_tags[0:1];reg [3:0] result_slots[0:1];reg [1:0] result_last;
 reg pending,pending_slot,favor_read;
 wire pop=m_valid && m_ready;
 assign m_valid=used!=0 && complete[head];
 assign m_data=results[head];assign m_tag=result_tags[head];assign m_slot=result_slots[head];assign m_last=result_last[head];
 wire [3:0] physical_alloc=alloc_slot & 4'(RING_ROWS-1);
 wire [3:0] physical_write=w_slot & 4'(RING_ROWS-1);
 wire [3:0] physical_read=r_slot & 4'(RING_ROWS-1);
 wire [3:0] physical_release=result_slots[head] & 4'(RING_ROWS-1);
 wire logical_write_matches,logical_read_matches;
 generate if(RING_ROWS==16)begin: original_logical_slots
  assign owned_rows=owned;assign full_rows=full;
  assign logical_write_matches=1'b1;assign logical_read_matches=1'b1;
 end else begin: aliased_logical_slots
  reg [3:0] logical_owner[0:RING_ROWS-1];
  assign logical_write_matches=logical_owner[physical_write]==w_slot;
  assign logical_read_matches=logical_owner[physical_read]==r_slot;
  for(genvar slot_id=0;slot_id<16;slot_id=slot_id+1)begin: public_slots
   localparam PHYSICAL=slot_id%RING_ROWS;
   assign owned_rows[slot_id]=owned[PHYSICAL] && logical_owner[PHYSICAL]==slot_id;
   assign full_rows[slot_id]=full[PHYSICAL] && logical_owner[PHYSICAL]==slot_id;
  end
  always @(posedge clk)if(rst_n && alloc_valid && alloc_ready)logical_owner[physical_alloc]<=alloc_slot;
 end endgenerate
 assign reserved=used;
 assign alloc_ready=!owned[physical_alloc];
 wire w_legal=logical_write_matches && owned[physical_write] && tags[physical_write]==w_tag && written[physical_write]<64;
 wire r_owned=logical_read_matches && owned[physical_read] && tags[physical_read]==r_tag;
 wire r_legal=r_owned && full[physical_read] && read_issued[physical_read]<64;
 wire want_write=w_valid && w_legal;
 wire want_read=r_valid && r_legal && (used<2 || pop);
 wire collision=want_write && want_read;
 reg port_locked,locked_write;
 wire choose_write=port_locked?locked_write:want_write && (!want_read || WRITE_PRIORITY || !favor_read);
 assign payload_valid=rst_n && (choose_write?want_write:want_read);
 assign payload_write=choose_write;
 assign payload_address=choose_write?{physical_write[3:0],written[physical_write][5:0]}:{physical_read[3:0],read_issued[physical_read][5:0]};
 assign payload_wdata=w_data;
 assign w_ready=w_legal && choose_write && payload_ready;
 assign r_ready=r_legal && (used<2 || pop) && !choose_write && payload_ready;
 always @(posedge clk)begin
  if(!rst_n)begin port_locked<=0;locked_write<=0;end
  else begin
   if(payload_valid && !payload_ready)begin port_locked<=1;locked_write<=choose_write;end
   if(payload_valid && payload_ready)port_locked<=0;
  end
 end
 wire write_fire=w_valid && w_ready,read_fire=r_valid && r_ready;
 assign fault=(w_valid && !w_legal) || (r_valid && (!r_owned || (full[physical_read] && read_issued[physical_read]>=64)));
 wire [31:0] read_data=payload_rdata;
 always @(posedge clk)begin
  if(!rst_n)begin owned<=0;full<=0;used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;favor_read<=0;end
  else begin
   if(alloc_valid && alloc_ready)begin
    owned[physical_alloc]<=1;full[physical_alloc]<=0;tags[physical_alloc]<=alloc_tag;written[physical_alloc]<=0;read_issued[physical_alloc]<=0;
   end
   if(write_fire)begin written[physical_write]<=written[physical_write]+1'b1;if(written[physical_write]==63)full[physical_write]<=1;end
   case({read_fire,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)begin
    complete[head]<=0;head<=!head;
    if(result_last[head])begin owned[physical_release]<=0;full[physical_release]<=0;end
   end
   if(read_fire)begin
    result_tags[tail]<=r_tag;result_slots[tail]<=r_slot;result_last[tail]<=read_issued[physical_read]==63;
    complete[tail]<=0;tail<=!tail;read_issued[physical_read]<=read_issued[physical_read]+1'b1;
   end
   pending<=read_fire;
   if(read_fire)pending_slot<=tail;
   if(pending)begin results[pending_slot]<=read_data;complete[pending_slot]<=1;end
   if(collision)favor_read<=write_fire;
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(used>2)$fatal(1,"ring response credit overflow");
  if(read_fire && write_fire)$fatal(1,"single-port ring conflict");
  if(pop && !owned[physical_release])$fatal(1,"ring row released before last consumer");
 end
`endif
`ifndef SYNTHESIS
 initial if(RING_ROWS!=16)$fatal(1,"leased H ring is fixed to existing-store H16 map");
`endif
endmodule
