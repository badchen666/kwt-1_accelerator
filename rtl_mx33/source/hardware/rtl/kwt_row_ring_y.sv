// One physical 1024x32 single-port ring, sixteen complete 64-word rows.
// Row ownership survives until the final returned word is consumed.
// Two reserved return slots sustain one read per available port cycle.
module kwt_row_ring_y #(parameter WRITE_PRIORITY=0)(
 output vy_read_en,vy_write_en,output [9:0] vy_read_address,vy_write_address,
 output [31:0] vy_write_data,input [31:0] vy_read_data,

 input clk,rst_n,
 input alloc_valid,output alloc_ready,input [3:0] alloc_slot,input [31:0] alloc_tag,
 input w_valid,output w_ready,input [3:0] w_slot,input [31:0] w_tag,w_data,
 input r_valid,output r_ready,input [3:0] r_slot,input [31:0] r_tag,
 output m_valid,input m_ready,output [31:0] m_data,m_tag,output [3:0] m_slot,output m_last,
 output [15:0] owned_rows,full_rows,output [1:0] reserved,output fault
);

 wire [3:0] physical_alloc=alloc_slot & 4'd1;
 wire [3:0] physical_write=w_slot & 4'd1;
 wire [3:0] physical_read=r_slot & 4'd1;
 reg [3:0] logical_owner[0:15];
 reg [15:0] owned,full;
 reg [31:0] tags[0:15];reg [6:0] written[0:15],read_issued[0:15];
 reg [1:0] used,complete;reg head,tail;
 reg [31:0] results[0:1],result_tags[0:1];reg [3:0] result_slots[0:1];reg [1:0] result_last;
 reg pending,pending_slot,favor_read;
 wire pop=m_valid && m_ready;
 assign m_valid=used!=0 && complete[head];
 assign m_data=results[head];assign m_tag=result_tags[head];assign m_slot=result_slots[head];assign m_last=result_last[head];

 generate for(genvar s=0;s<16;s=s+1)begin: public_rows
  localparam P=s%2;
  assign owned_rows[s]=owned[P] && logical_owner[P]==s;
  assign full_rows[s]=full[P] && logical_owner[P]==s;
 end endgenerate
 assign reserved=used;
 assign alloc_ready=!owned[physical_alloc];
 wire w_legal=owned[physical_write] && logical_owner[physical_write]==w_slot && tags[physical_write]==w_tag && written[physical_write]<64;
 wire r_owned=owned[physical_read] && logical_owner[physical_read]==r_slot && tags[physical_read]==r_tag;
 wire r_legal=r_owned && full[physical_read] && read_issued[physical_read]<64;
 wire want_write=w_valid && w_legal;
 wire want_read=r_valid && r_legal && (used<2 || pop);
 wire collision=want_write && want_read;
 assign w_ready=w_legal && (!collision || WRITE_PRIORITY || !favor_read);
 assign r_ready=r_legal && (used<2 || pop) && (!collision || (!WRITE_PRIORITY && favor_read));
 wire write_fire=w_valid && w_ready,read_fire=r_valid && r_ready;
 assign fault=(w_valid && !w_legal) || (r_valid && (!r_owned || (full[physical_read] && read_issued[physical_read]>=64)));
 wire [31:0] read_data;
 assign vy_read_en=read_fire;
 assign vy_write_en=rst_n && write_fire;
 assign vy_read_address=10'({r_slot[0:0],read_issued[physical_read][5:0]});assign vy_write_address=10'({w_slot[0:0],written[physical_write][5:0]});
 assign vy_write_data=w_data;
 round4_sram_tap #(.ADDR_W(7)) storage(
  .read_en(read_fire),.read_address({r_slot[0:0],read_issued[physical_read][5:0]}),.read_data(read_data),.backing_data(vy_read_data),
  .write_en(rst_n && write_fire),.write_address({w_slot[0:0],written[physical_write][5:0]}),.write_data(w_data));
 always @(posedge clk)begin
  if(!rst_n)begin owned<=0;full<=0;used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;favor_read<=0;end
  else begin
   if(alloc_valid && alloc_ready)begin
    owned[physical_alloc]<=1;logical_owner[physical_alloc]<=alloc_slot;full[physical_alloc]<=0;tags[physical_alloc]<=alloc_tag;written[physical_alloc]<=0;read_issued[physical_alloc]<=0;
   end
   if(write_fire)begin written[physical_write]<=written[physical_write]+1'b1;if(written[physical_write]==63)full[physical_write]<=1;end
   case({read_fire,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)begin
    complete[head]<=0;head<=!head;
    if(result_last[head])begin owned[result_slots[head] & 4'd1]<=0;full[result_slots[head] & 4'd1]<=0;end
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
  if(pop && !owned[result_slots[head] & 4'd1])$fatal(1,"ring row released before last consumer");
 end
`endif
endmodule
