// KWT plugin: decode MX33 groups to the existing 264-bit weight banks.
// The generic platform transports bytes and epochs; this file owns KWT layout.
// Directory: word0 = task/layer epoch, word1 = monotonic published dependency mask.
module kwt_segment_prefetch(
 output [15:0] projection_tiles_valid,output [15:0] resident_projection_tiles[0:2],output [2:0] projection_weights_loaded,
 input clk,rst_n,enable,cancel,input [15:0] epoch,input [31:0] parameter_base,
 input [3:0] consume_op,input consume_valid,output consume_ready,
 output weight_valid,input weight_ready,output [263:0] weight_data,output weight_last,
 output reg [6:0] published_X_rows,output reg [4:0] source_projection_tiles[0:2],output reg [11:0] published,output reg [23:0] published_tiles,output fault,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input rsp_valid,output rsp_ready,input [255:0] rsp_data,input [15:0] rsp_tag,input rsp_error,
 output [2:0] slot0_state,slot1_state,
 output mem_rvalid,input mem_rready,output [3:0] mem_rbank,output [6:0] mem_raddr,input [263:0] mem_rdata,
 output mem_wvalid,input mem_wready,output [3:0] mem_wbank,output [6:0] mem_waddr,output [263:0] mem_wdata,
 output source_load_complete
);
 localparam POLL=0,POLL_WAIT=1,ALLOC=2,USTART=3,FETCH=4,WAIT_FREE=5,QUIET=6;
 reg [3:0] tile_index;wire [7:0] global_block={1'b0,tile_index,3'b0}+blocks;
 reg [2:0] state;reg [3:0] next_op;reg slot;reg [7:0] issued,received,blocks;
 reg error;reg [7:0] poll_delay,poll_interval;wire alive=enable && !cancel;
 wire alloc_ready,fill_ready,take_ready,bank_fault;
 wire unpack_ready,uv,ud;
 wire first_tile_in_group=tile_index[1:0]==0;
 wire [7:0] read_limit=first_tile_in_group?8'd9:8'd8;
 wire [7:0] tile_line={1'b0,tile_index,3'b0}+{6'b0,tile_index[3:2]}+{7'b0,!first_tile_in_group};
 wire scale_line=first_tile_in_group && received==0;
 wire [2:0] code_index=received[2:0]-{2'b0,first_tile_in_group};
 wire [263:0] udata;
 assign source_load_complete=state==FETCH && ud && received==read_limit && blocks==8 && tile_index==15 && !fault;
 assign fault=error || bank_fault;
 wire expected_slot_free=slot?(slot1_state==0):(slot0_state==0);
 // The old slot payload is bypassed. Every block is written once, here.
reg [15:0] final_tiles[0:2];
 generate for(genvar w=0;w<3;w=w+1)begin
  assign resident_projection_tiles[w]=alive?final_tiles[w]:16'b0;
  assign projection_weights_loaded[w]=&final_tiles[w];
 end endgenerate
 assign projection_tiles_valid=consume_op>=1 && consume_op<=3?resident_projection_tiles[consume_op-1]:16'b0;
 assign consume_ready=&projection_tiles_valid[1:0];
 assign alloc_ready=1;assign fill_ready=mem_wready;
 assign mem_wvalid=alive && state==FETCH && uv;
 assign mem_wbank=4'(((next_op==3?global_block[3:1]:{global_block[2:1],global_block[6]})+(next_op==2?4:0))%8);
 assign mem_waddr=(next_op==1?7'd80:next_op==2?7'd96:7'd112)+(next_op==3?{global_block[6:4],global_block[0]}:{global_block[5:3],global_block[0]});assign mem_wdata=udata;
 assign mem_rvalid=0;assign mem_rbank=0;assign mem_raddr=0;
 assign weight_valid=0;assign weight_data=0;assign weight_last=0;
 assign slot0_state=0;assign slot1_state=0;assign bank_fault=0;
 always @(posedge clk)begin
  if(!rst_n || !alive)for(integer w=0;w<3;w=w+1)final_tiles[w]<=0;
  else if(mem_wvalid && mem_wready && blocks==7)final_tiles[next_op-1][tile_index]<=1;
 end
 // Q and K alternate tiles. V reuses the Q scale buffer after Q/K drain.
 kwt_mx33_weight_unpack #(.DUAL_SCALE_BANK(1)) unpack(
  .clk(clk),.rst_n(rst_n && alive && (state==USTART || state==FETCH) && !fault),
  .s_valid(state==FETCH && rsp_valid && !rsp_error),.s_ready(unpack_ready),.s_data(rsp_data),
  .s_is_scale(scale_line),.scale_bank(next_op==2),.scale_index({tile_index[1:0],code_index}),
  .s_last(received==read_limit-1'b1),
  .m_valid(uv),.m_ready(fill_ready),.m_data(udata),.done(ud));
 assign r_valid=alive && !fault && ((state==POLL && poll_delay==0) || (state==FETCH && issued<read_limit));
 assign r_addr=state==POLL?32'ha007f000:parameter_base+(32'(next_op-1)*4224)+((32'(tile_line)+32'(issued))<<5);
 assign r_tag=state==POLL?16'hda00:{8'hdb,issued};
 assign rsp_ready=fault || !alive || rsp_error || state==POLL_WAIT || (state==FETCH && unpack_ready);
 always @(posedge clk)begin
  if(!rst_n || !alive)begin tile_index<=0;state<=POLL;next_op<=1;slot<=0;issued<=0;received<=0;blocks<=0;published<=0;published_tiles<=0;published_X_rows<=0;for(integer p=0;p<3;p=p+1)source_projection_tiles[p]<=0;error<=0;poll_delay<=0;poll_interval<=31;end
  else begin
   if(poll_delay!=0)poll_delay<=poll_delay-1'b1;
   if(rsp_valid && rsp_ready && rsp_error)error<=1;
   case(state)
    POLL:if(r_valid && r_ready)state<=POLL_WAIT;
    POLL_WAIT:if(rsp_valid && rsp_ready && !rsp_error)begin
     if(rsp_tag!=16'hda00)error<=1;
     if(rsp_data[31:0]=={16'b0,epoch})begin
      if((published & ~rsp_data[43:32])!=0)error<=1;
      published<=rsp_data[43:32];
      if(rsp_data[102:96]>99 || rsp_data[102:96]<published_X_rows)error<=1;
      published_X_rows<=rsp_data[102:96];
      for(integer p=0;p<3;p=p+1)begin
       if(rsp_data[128+p*5+:5]>16 || rsp_data[128+p*5+:5]<source_projection_tiles[p])error<=1;
       source_projection_tiles[p]<=rsp_data[128+p*5+:5];
      end
      if((published_tiles & ~rsp_data[87:64])!=0)error<=1;
      published_tiles<=rsp_data[87:64];
      if(published!=rsp_data[43:32] || published_tiles!=rsp_data[87:64] || published_X_rows!=rsp_data[102:96] || source_projection_tiles[0]!=rsp_data[132:128] || source_projection_tiles[1]!=rsp_data[137:133] || source_projection_tiles[2]!=rsp_data[142:138])poll_interval<=31;
      else if(poll_interval<255)poll_interval<=(poll_interval<<1)|8'b1;
      if(next_op<=3 && rsp_data[32+next_op] && tile_index<rsp_data[128+5*(int'(next_op)-1)+:5])state<=WAIT_FREE;
      else if(next_op>3 && rsp_data[43:32]==12'hfff)state<=QUIET;
      else begin state<=POLL;poll_delay<=poll_interval;end
     end else begin state<=POLL;poll_delay<=poll_interval;end
    end
    WAIT_FREE:if(next_op<=2 || (consume_op==next_op && (consume_valid || tile_index!=0)))state<=ALLOC;else begin state<=POLL;poll_delay<=31;end
    ALLOC:if(alloc_ready)begin issued<=0;received<=0;blocks<=0;state<=USTART;end
    USTART:state<=FETCH;
    FETCH:begin
     if(r_valid && r_ready)issued<=issued+1'b1;
     if(rsp_valid && rsp_ready)begin received<=received+1'b1;if(rsp_tag!={8'hdb,received})error<=1;end
     if(uv && fill_ready)blocks<=blocks+1'b1;
     if(ud)begin
      if(received!=read_limit || blocks!=8)error<=1;
      if(next_op==1)next_op<=2;
      else if(next_op==2)begin
       if(tile_index==15)begin next_op<=3;tile_index<=0;end
       else begin next_op<=1;tile_index<=tile_index+1'b1;end
      end else if(tile_index==15)next_op<=4;
      else tile_index<=tile_index+1'b1;
      slot<=!slot;state<=POLL;
     end
    end
    default:;
   endcase
  end
 end
`ifndef SYNTHESIS
 initial begin
`ifdef KWT_BCR0
  $fatal(1,"alternating projection tile driver requires frozen flat shared-SRAM publication");
`endif
 end
 always @(posedge clk)if(rst_n && alive && mem_wvalid && mem_wready)begin
  if(blocks>=8 || global_block>=128 || !published[next_op] || tile_index>=source_projection_tiles[next_op-1])$fatal(1,"projection tile uncommitted source/range");
 end
`endif
endmodule
