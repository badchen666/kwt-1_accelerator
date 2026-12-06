// Two 32x64 FP32 tiles, each split by column parity into two SP1024x32 banks.
// Fill one tile while reading another. Two return slots preserve paired columns.
module kwt_v_tile #(parameter COLUMNS=64,TILE_ROWS=32,SHARE_BANKS=0)(
 input vy_owner,vy_read_en,vy_write_en,
 input [9:0] vy_read_address,vy_write_address,input [31:0] vy_write_data,
 output [31:0] vy_read_data,

 input clk,rst_n,
 input alloc_valid,output alloc_ready,input alloc_slot,input [5:0] alloc_rows,input [31:0] alloc_tag,
 input [1:0] w_valid,output [1:0] w_ready,input [1:0] w_tile,
 input [31:0] w_data[0:1],
 input cmd_valid,output cmd_ready,input cmd_tile,input [4:0] cmd_pair,
 output m_valid,input m_ready,output [31:0] m_data[0:1],output [31:0] m_tag,
 output [4:0] m_pair,m_token,output [5:0] m_length,output m_last,
 output [1:0] owned_tiles,output fault
);
 localparam FREE=0,FILL=1,FULL=2;
 reg [1:0] state[0:1];reg [5:0] rows[0:1],pairs[0:1];reg [31:0] tags[0:1];
 reg [10:0] written[0:1][0:1];
 reg reading,read_tile;reg [4:0] read_pair,read_token;
 reg [1:0] used,complete;reg head,tail,pending,pending_slot;
 reg [63:0] data[0:1];reg [31:0] result_tag[0:1];
 reg [4:0] result_pair[0:1],result_token[0:1];reg [5:0] result_length[0:1];reg [1:0] result_last,result_tile;
 wire pop=m_valid && m_ready;
 wire read_wanted=reading && (SHARE_BANKS?used<2:(used<2 || pop));
 wire [1:0] write_eligible;
 wire write_competition=|(w_valid & write_eligible);
 reg favor_read;
 wire shared_conflict=SHARE_BANKS && read_wanted && write_competition;
 wire read_fire=read_wanted && (!SHARE_BANKS || !write_competition || favor_read);
 wire [1:0] write_fire=w_valid & w_ready;
 wire [31:0] q[0:1][0:1];
 localparam PAIRS=COLUMNS/2,LOGICAL_DEPTH=TILE_ROWS*PAIRS;
 // Y owns addresses0..127 after V drains, including in the isolated V1-I
 // comparison where each 16x8 sub-tile itself uses only64 words per parity.
 localparam DEPTH=SHARE_BANKS?2*LOGICAL_DEPTH:(LOGICAL_DEPTH<128?128:LOGICAL_DEPTH),ADDRESS_BITS=$clog2(DEPTH);
 assign vy_read_data=q[0][0];
 assign alloc_ready=state[alloc_slot]==FREE;
 assign cmd_ready=!reading && state[cmd_tile]==FULL && pairs[cmd_tile]<PAIRS && cmd_pair==pairs[cmd_tile];
 assign m_valid=used!=0 && complete[head];
 assign m_data[0]=data[head][31:0];assign m_data[1]=data[head][63:32];
 assign m_tag=result_tag[head];assign m_pair=result_pair[head];assign m_token=result_token[head];
 assign m_length=result_length[head];assign m_last=result_last[head];
 assign owned_tiles={state[1]!=FREE,state[0]!=FREE};
 assign fault=(alloc_valid && alloc_ready && (alloc_rows==0 || alloc_rows>TILE_ROWS));
 generate
`ifdef KWT_V1
 if(SHARE_BANKS)begin: shared
  for(genvar l=0;l<2;l=l+1)begin: parity
   wire y_owner=l==0 && vy_owner;
   wire [9:0] read_address=y_owner?vy_read_address:10'(int'(read_tile)*LOGICAL_DEPTH+int'(read_token)*PAIRS+int'(read_pair));
   wire [9:0] write_address=y_owner?vy_write_address:10'(int'(w_tile[l])*LOGICAL_DEPTH+int'(written[w_tile[l]][l]));
   wire [31:0] read_data;
   assign q[0][l]=read_data;assign q[1][l]=read_data;
   pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(DEPTH),.DUAL_PORT(0)) storage(
    .clk(clk),.read_en(y_owner?vy_read_en:read_fire),.read_address(read_address[ADDRESS_BITS-1:0]),.read_data(read_data),
    .write_en(y_owner?vy_write_en:rst_n && write_fire[l]),.write_address(write_address[ADDRESS_BITS-1:0]),.write_data(y_owner?vy_write_data:w_data[l]),.write_mask(32'hffffffff));
  end
 end else begin: independent
`endif
 for(genvar t=0;t<2;t=t+1)begin: tiles
  for(genvar l=0;l<2;l=l+1)begin: parity
   wire rd=read_fire && read_tile==t;
   wire y_owner=(t==0 && l==0) && vy_owner;
   wire wr=write_fire[l] && w_tile[l]==t;
   wire [9:0] read_address=y_owner?vy_read_address:10'(int'(read_token)*PAIRS+int'(read_pair));
   wire [9:0] write_address=y_owner?vy_write_address:written[t][l][9:0];
   pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(DEPTH),.DUAL_PORT(0)) storage(
    .clk(clk),.read_en(y_owner?vy_read_en:rd),.read_address(read_address[ADDRESS_BITS-1:0]),.read_data(q[t][l]),
    .write_en(y_owner?vy_write_en:rst_n && wr),.write_address(write_address[ADDRESS_BITS-1:0]),.write_data(y_owner?vy_write_data:w_data[l]),.write_mask(32'hffffffff));
  end
 end
`ifdef KWT_V1
 end
`endif
 for(genvar l=0;l<2;l=l+1)begin: write_ready
  assign write_eligible[l]=state[w_tile[l]]==FILL && written[w_tile[l]][l]<(11'(rows[w_tile[l]])*PAIRS);
  // Registered arbitration and read demand determine credit independently of
  // producer valid. Paired V producers may qualify valid with the other ready.
  assign w_ready[l]=write_eligible[l] && !(SHARE_BANKS && read_wanted && favor_read);
 end endgenerate
 reg pending_tile;
 always @(posedge clk)begin
  if(!rst_n)begin
   state[0]<=FREE;state[1]<=FREE;used<=0;complete<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;reading<=0;favor_read<=0;
  end else begin
   if(shared_conflict)favor_read<=!favor_read;
   if(alloc_valid && alloc_ready)begin
    state[alloc_slot]<=FILL;rows[alloc_slot]<=alloc_rows;tags[alloc_slot]<=alloc_tag;pairs[alloc_slot]<=0;
    written[alloc_slot][0]<=0;written[alloc_slot][1]<=0;
   end
   for(integer t=0;t<2;t=t+1)begin
    for(integer l=0;l<2;l=l+1)if(write_fire[l] && w_tile[l]==t)written[t][l]<=written[t][l]+1'b1;
    if(state[t]==FILL && written[t][0]+(write_fire[0] && w_tile[0]==t)==(11'(rows[t])*PAIRS) &&
       written[t][1]+(write_fire[1] && w_tile[1]==t)==(11'(rows[t])*PAIRS))state[t]<=FULL;
   end
   if(cmd_valid && cmd_ready)begin reading<=1;read_tile<=cmd_tile;read_pair<=cmd_pair;read_token<=0;pairs[cmd_tile]<=pairs[cmd_tile]+1'b1;end
   case({read_fire,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)begin
    complete[head]<=0;head<=!head;
    if(result_last[head] && result_pair[head]==PAIRS-1)state[result_tile[head]]<=FREE;
   end
   if(read_fire)begin
    result_tag[tail]<=tags[read_tile];result_pair[tail]<=read_pair;result_token[tail]<=read_token;
    result_length[tail]<=rows[read_tile];result_last[tail]<=read_token==rows[read_tile]-1;result_tile[tail]<=read_tile;
    complete[tail]<=0;tail<=!tail;
    if(read_token==rows[read_tile]-1)reading<=0;else read_token<=read_token+1'b1;
   end
   pending<=read_fire;
   if(read_fire)begin pending_slot<=tail;pending_tile<=read_tile;end
   if(pending)begin data[pending_slot]<={q[pending_tile][1],q[pending_tile][0]};complete[pending_slot]<=1;end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(vy_owner)begin
  if(used!=0 || pending || reading || (|write_fire))$fatal(1,"V/Y owner changed before V responses drained");
  if(COLUMNS==8 && ((vy_read_en && vy_read_address>=128) || (vy_write_en && vy_write_address>=128)))$fatal(1,"V0 Y address outside shared 128-word bank");
 end
 initial if(COLUMNS!=8 && COLUMNS!=64)$fatal(1,"Unsupported V tile geometry");
 initial if((TILE_ROWS!=16 && TILE_ROWS!=32) || (SHARE_BANKS && (TILE_ROWS!=16 || COLUMNS!=8)))$fatal(1,"Unsupported V tile sharing geometry");

 always @(posedge clk)if(rst_n && used>2)$fatal(1,"V tile return credit overflow");
 always @(posedge clk)if(rst_n && SHARE_BANKS && read_fire && (|write_fire))$fatal(1,"V1 shared tile SP collision");
`endif
endmodule
