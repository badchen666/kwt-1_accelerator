// Step-specific phase-B loader. Every weight, bias and LN segment has its own
// publication dependency. QK/PV do not depend on this client's completion.
`ifndef R3_W_TILE
`define R3_W_TILE 128
`endif
module kwt_backend_parameter_load #(parameter W_TILE=`R3_W_TILE)(
 input weight_valid,output weight_accept,input [3:0] weight_op,input [7:0] weight_column_base,input [31:0] weight_job_tag,
 output reg weight_done,output reg [31:0] weight_done_tag,output weight_block_accepted,output scalar_done,
 input clk,rst_n,start_valid,output start_ready,input [31:0] start_base,input [11:0] published,input [23:0] published_tiles,input activation_banks_available,
 output busy,output reg done,output reg error,output [3:0] phase,output reg [31:0] scalar_cycles,
 output reg [7:0] weight_tiles_loaded[0:2],
 output reg [2:0] weight_ready,bias_loaded,output reg [1:0] ln_loaded,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input rsp_valid,output rsp_ready,input [255:0] rsp_data,input [15:0] rsp_tag,input rsp_error,input frontend_idle,
 output b_valid,input b_ready,output [3:0] b_bank,output [6:0] b_address,output [263:0] b_data,
 output [1:0] bias_valid,input [1:0] bias_ready,output [1:0] bias_kind,output [6:0] bias_index[0:1],output [31:0] bias_data[0:1],
 output [1:0] p_valid,input [1:0] p_ready,output [6:0] p_index[0:1],output [31:0] p_data[0:1],output [1:0] p_last,
 output weight_source_complete
);
 localparam IDLE=0,WAIT_SEG=1,WSTART=2,WEIGHT=3,SCALAR=4,DRAIN=5;
 // Segment order: Wo, bc, LN1, W1, b1, W2, b2, LN2.
 reg [10:0] requested_base;reg [15:0] requested_blocks;reg [31:0] active_job_tag;
 reg [5:0] weight_generation;reg scalar_finished;
 reg [2:0] state,segment,tile_index;reg [2:0] next_tile[0:2];reg [7:0] operation_loaded;reg [31:0] base;reg [10:0] issued,received,weight_index;
 reg [7:0] scalar_sent;reg [255:0] carry[0:1];reg [1:0] full,pair_taken;reg [2:0] word_index;
 wire is_weight=segment==0 || segment==3 || segment==5;
 assign weight_source_complete=state==DRAIN && is_weight && frontend_idle && !error;
 wire is_pair=segment==4,is_ln=segment==2 || segment==7;
 wire [3:0] dependency=segment==0?4:segment==1?5:segment==2?6:segment==3?7:segment==4?8:segment==5?9:segment==6?10:11;
 wire [31:0] offset=segment==0?12672:segment==1?50688:segment==2?52224:segment==3?16896:segment==4?50944:segment==5?33792:segment==6?51968:52736;
 wire [1:0] weight_group=segment==0?0:segment==3?1:2;
 wire [15:0] operation_blocks=segment==0?128:512;
 wire [10:0] tile_base=requested_base;
 wire [15:0] block_limit=requested_blocks;
 wire [10:0] global_weight_index=tile_base+weight_index;
 wire [10:0] read_limit=is_weight?11'(block_limit*33/32):is_pair?32:is_ln?16:8;
 wire [8:0] scalar_limit=is_pair || is_ln?128:64;
 wire unpack_ready,unpack_done;
 reg [5:0] line_in_group;
 wire [4:0] scale_index=line_in_group[4:0]-1'b1;
 always @(posedge clk)begin
  if(!rst_n || state!=WEIGHT)line_in_group<=0;
  else if(rsp_valid && rsp_ready)
   line_in_group<=line_in_group==32?6'd0:line_in_group+1'b1;
 end
 assign phase={1'b0,state};assign busy=state!=IDLE;assign start_ready=state==IDLE;
 assign r_valid=(state==WEIGHT || state==SCALAR) && issued<read_limit && !error;
 assign r_addr=base+offset+(is_weight?32'(tile_base)*33:0)+(32'(issued)<<5);
 assign r_tag=is_weight?{weight_generation,issued[9:0]}:{segment,tile_index,issued[9:0]};
 wire [1:0] pair_fire=is_pair?(bias_valid & bias_ready):0;
 wire pair_complete=(&full) && (&(pair_taken | pair_fire));
 wire scalar_pop=state==SCALAR && (is_pair?pair_complete:full[0] && (is_ln?p_ready[segment==7]:bias_ready[0]));
 wire last_word=word_index==(is_pair?3:7);
 wire scalar_room=full==0 || (scalar_pop && last_word);
 assign rsp_ready=error || rsp_error || (state==WEIGHT?unpack_ready:state==SCALAR?scalar_room:1'b0);
 kwt_mx33_weight_unpack unpack(
  .clk(clk),.rst_n(rst_n && (state==WSTART || state==WEIGHT) && !error),
  .s_valid(state==WEIGHT && rsp_valid && !rsp_error),.s_ready(unpack_ready),.s_data(rsp_data),
  .s_is_scale(line_in_group==0),.scale_bank(1'b0),.scale_index(scale_index),
  .s_last(received==read_limit-1'b1),
  .m_valid(b_valid),.m_ready(b_ready),.m_data(b_data),.done(unpack_done));
 wire [7:0] column=segment==5?{1'b0,global_weight_index[9:3]}:global_weight_index[8:1];
 assign b_bank=segment==5?4'(4+int'(global_weight_index[4:3])):segment==3?4'(1+(int'(weight_index)/2)%3):4'b0;
 assign b_address=segment==5?{global_weight_index[8:5],global_weight_index[2:0]}:segment==3?7'(66+2*((int'(weight_index)/2)/3)+int'(weight_index[0])):weight_index[6:0];
 assign bias_kind=segment==1?0:segment==4?1:2;
 assign bias_valid[0]=state==SCALAR && !is_ln && full[0] && (!is_pair || (full[1] && !pair_taken[0]));
 assign bias_valid[1]=state==SCALAR && is_pair && (&full) && !pair_taken[1];
 assign bias_index[0]=scalar_sent[6:0];assign bias_index[1]=scalar_sent[6:0];
 assign bias_data[0]=carry[0][word_index*32+:32];assign bias_data[1]=carry[1][word_index*32+:32];
 assign p_valid[0]=state==SCALAR && segment==2 && full[0];
 assign p_valid[1]=state==SCALAR && segment==7 && full[0];
 assign p_index[0]=scalar_sent[6:0];assign p_index[1]=scalar_sent[6:0];
 assign p_data[0]=carry[0][word_index*32+:32];assign p_data[1]=carry[0][word_index*32+:32];
 assign p_last={2{scalar_sent==127}};
 function automatic [3:0] segment_dependency(input [2:0] sid);
  segment_dependency=sid==0?4:sid==1?5:sid==2?6:sid==3?7:sid==4?8:sid==5?9:sid==6?10:11;
 endfunction
 function automatic [2:0] priority_segment(input integer rank);
  case(rank)
   0:priority_segment=1;1:priority_segment=0;2:priority_segment=2;3:priority_segment=4;
   4:priority_segment=3;5:priority_segment=6;6:priority_segment=5;default:priority_segment=7;
  endcase
 endfunction
 assign scalar_done=scalar_finished;
 wire valid_job=(weight_op==6 && weight_column_base==0) ||
                (weight_op==7 && weight_column_base[5:0]==0) ||
                (weight_op==8 && weight_column_base<64 && weight_column_base[2:0]==0);
 wire job_published=weight_op==6?published[4]:weight_op==7?published[7]:published[9];
 assign weight_accept=state==WAIT_SEG && scalar_finished && frontend_idle && valid_job && job_published && !error;
 assign weight_block_accepted=b_valid && b_ready;
 reg selected_valid;reg [2:0] selected_segment;integer sid;
 always @* begin
  selected_valid=0;selected_segment=0;sid=0;
  for(integer rank=0;rank<8;rank=rank+1)begin
   sid=int'(priority_segment(rank));
   if(!selected_valid && !operation_loaded[sid] &&
      (published[segment_dependency(3'(sid))] ||
       (sid==0 && published_tiles[next_tile[0]]) ||
       (sid==3 && published_tiles[8+next_tile[1]]) ||
       (sid==5 && published_tiles[16+next_tile[2]])) &&
      ((sid!=3 && sid!=5) || activation_banks_available))begin selected_valid=1;selected_segment=3'(sid);end
  end
 end
 always @(posedge clk)begin
  if(!rst_n)begin
   requested_base<=0;requested_blocks<=0;active_job_tag<=0;weight_generation<=0;scalar_finished<=0;weight_done<=0;weight_done_tag<=0;state<=IDLE;segment<=0;tile_index<=0;operation_loaded<=8'h29;for(integer w=0;w<3;w=w+1)begin next_tile[w]<=0;weight_tiles_loaded[w]<=0;end base<=0;done<=0;error<=0;issued<=0;received<=0;weight_index<=0;
   scalar_sent<=0;full<=0;pair_taken<=0;word_index<=0;scalar_cycles<=0;weight_ready<=0;bias_loaded<=0;ln_loaded<=0;
  end else begin
   done<=0;weight_done<=0;
   if(start_valid && start_ready)begin
    scalar_finished<=0;state<=WAIT_SEG;segment<=0;tile_index<=0;operation_loaded<=8'h29;for(integer w=0;w<3;w=w+1)begin next_tile[w]<=0;weight_tiles_loaded[w]<=0;end base<=start_base;error<=0;weight_ready<=0;bias_loaded<=0;ln_loaded<=0;scalar_cycles<=0;
    issued<=0;received<=0;weight_index<=0;scalar_sent<=0;full<=0;pair_taken<=0;word_index<=0;
   end
   if(state==WAIT_SEG)begin
    if((&operation_loaded) && !scalar_finished)begin scalar_finished<=1;done<=1;end
    if(weight_valid && weight_accept)begin
     segment<=weight_op==6?0:weight_op==7?3:5;tile_index<=0;
     requested_base<=weight_op==8?11'(weight_column_base)*8:11'(weight_column_base)*2;
     requested_blocks<=weight_op==8?64:128;active_job_tag<=weight_job_tag;
     weight_generation<=weight_generation+1'b1;state<=WSTART;
    end
    else if(selected_valid && !scalar_finished)begin
     segment<=selected_segment;
     tile_index<=selected_segment==0?next_tile[0]:selected_segment==3?next_tile[1]:selected_segment==5?next_tile[2]:0;
     state<=selected_segment==0 || selected_segment==3 || selected_segment==5?WSTART:SCALAR;
    end
   end
   if(state==WSTART)state<=WEIGHT;
   if(r_valid && r_ready)issued<=issued+1'b1;
   if(rsp_valid && rsp_ready)begin
    received<=received+1'b1;
    if(rsp_error || rsp_tag!=(is_weight?{weight_generation,received[9:0]}:{segment,tile_index,received[9:0]}))error<=1;
   end
   if(b_valid && b_ready)weight_index<=weight_index+1'b1;
   if(state==WEIGHT && unpack_done)begin
    if(weight_index!=block_limit || received!=read_limit)error<=1;
    state<=DRAIN;
   end
   if(state==SCALAR)begin
    scalar_cycles<=scalar_cycles+1'b1;pair_taken<=pair_taken | pair_fire;
    if(scalar_pop)begin
     pair_taken<=0;scalar_sent<=scalar_sent+1'b1;
     if(last_word)begin word_index<=0;full<=0;end else word_index<=word_index+1'b1;
    end
    if(rsp_valid && rsp_ready && !rsp_error)begin
     if(is_pair)begin
      for(integer i=0;i<4;i=i+1)begin carry[0][i*32+:32]<=rsp_data[i*64+:32];carry[1][i*32+:32]<=rsp_data[i*64+32+:32];end
      full<=3;
     end else begin carry[0]<=rsp_data;full[0]<=1;end
    end
    if(scalar_sent==scalar_limit && full==0)state<=DRAIN;
   end
   if(state==DRAIN && frontend_idle)begin
    if(is_weight)begin weight_done<=1;weight_done_tag<=active_job_tag;end
    else operation_loaded[segment]<=1;
    if(segment==1 || segment==4 || segment==6)bias_loaded[segment==1?0:segment==4?1:2]<=1;
    if(is_ln)ln_loaded[segment==7]<=1;
    issued<=0;received<=0;weight_index<=0;scalar_sent<=0;full<=0;pair_taken<=0;word_index<=0;
    state<=WAIT_SEG;
   end
  end
 end
endmodule
