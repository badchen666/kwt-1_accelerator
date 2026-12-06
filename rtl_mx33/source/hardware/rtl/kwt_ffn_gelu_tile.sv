`include "kwt_quant_links.svh"
`ifdef KWT_G0
`include "kwt_stream_gelu_pair_adapter.svh"
`endif
// Five-core FFN1 reorder, two bias/GELU pipes and four TP GELU banks.
// Two lanes borrow the global quantization pool, forwarding each ready block.
module kwt_ffn_gelu_tile(output [6:0] raw_rows_retired,input lease_rvalid,input [2:0] lease_rbank,input [6:0] lease_raddress,output lease_rready,output [31:0] lease_rdata,
 input lease_wvalid,input [2:0] lease_wbank,input [6:0] lease_waddress,input [31:0] lease_wdata,output lease_wready,

`include "kwt_shared_quant_ports.svh"
 input clk,rst_n,enable,tile_active,input [6:0] row_base,row_limit,input [1:0] tile_index,output tile_done,input [7:0] epoch,input [3:0] version,
 input [1:0] bias_valid,output [1:0] bias_ready,input [6:0] bias_index[0:1],input [31:0] bias_data[0:1],
 input [4:0] s_valid,output reg [4:0] s_ready,input [31:0] s_data[0:4],s_tag[0:4],input [4:0] s_error,
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg error,output [15:0] gelu_words
);
 wire child_reset=rst_n && enable && !error;
 wire raw_reset=child_reset && tile_active;
 assign raw_rows_retired=raw_retired;
`ifndef KWT_G0
 assign shared_reset_n=child_reset;assign shared_status_ready=2'b11;
`endif
 assign bias_ready={2{!enable}};
 wire raw_valid,raw_ready,raw_last,raw_error;wire [31:0] raw_data[0:1];wire [6:0] raw_row,raw_retired;wire [7:0] raw_column;
 wire [4:0] local_valid,local_ready,local_error;wire [31:0] local_data[0:4],local_tag[0:4];
 wire [7:0] global_column=raw_column+{tile_index,6'b0};
 generate for(genvar c=0;c<5;c=c+1)begin: tile_port_rotation
  wire [2:0] source_port=3'((c+int'(tile_index)*64)%5);
  assign local_valid[c]=s_valid[source_port];assign local_error[c]=s_error[source_port];
  assign local_data[c]=s_data[source_port];
  assign local_tag[c]={s_tag[source_port][31:9],8'(s_tag[source_port][8:1]-{tile_index,6'b0}),s_tag[source_port][0]};
 end endgenerate
 always @* begin
  s_ready=0;
  for(integer c=0;c<5;c=c+1)s_ready[(c+int'(tile_index)*64)%5]=local_ready[c];
 end
 kwt_tile_matrix_rows #(.CORES(5),.COLUMNS(64),.OUTPUTS(2),.OP(7)) raw(.lease_rvalid(lease_rvalid),.lease_rbank(lease_rbank),.lease_raddress(lease_raddress),.lease_rready(lease_rready),.lease_rdata(lease_rdata),.lease_wvalid(lease_wvalid),.lease_wbank(lease_wbank),.lease_waddress(lease_waddress),.lease_wdata(lease_wdata),.lease_wready(lease_wready),
  .clk(clk),.rst_n(raw_reset),.row_base(row_base),.row_limit(row_limit),.epoch(epoch),.version(version),.s_valid(local_valid),.s_ready(local_ready),.s_data(local_data),.s_tag(local_tag),.s_error(local_error),
  .m_valid(raw_valid),.m_ready(raw_ready),.m_data(raw_data),.m_row(raw_row),.m_column(raw_column),.m_last(raw_last),.error(raw_error),.rows_retired(raw_retired));
 reg input_valid;reg [31:0] input_data[0:1],input_tag;reg input_last;
 wire [1:0] add_s_ready,add_valid,add_m_ready,add_last,gelu_s_ready,gelu_valid,gelu_last,gelu_error;
 wire [31:0] add_data[0:1],add_tag[0:1],gelu_data[0:1],gelu_tag[0:1],bias_q[0:1];wire [1:0] add_error[0:1];
 wire input_advance=!input_valid || (&add_s_ready);
 assign raw_ready=input_advance;
`ifdef KWT_G0
 wire direct_error,direct_done,g_ready;
 wire [15:0] words;
`else
 reg [1:0] occupied;reg [6:0] owner[0:1];reg [7:0] full[0:1],consumed[0:1];
 reg [15:0] words;
`endif
 assign gelu_words=words;
 wire [6:0] g_row=gelu_tag[0][15:9];wire [7:0] g_column=gelu_tag[0][8:1];
`ifndef KWT_G0
 wire g_ready=!occupied[g_row[0]] || owner[g_row[0]]==g_row;
`endif
 wire g_fire=(&gelu_valid) && g_ready;
`ifndef KWT_G0
 wire [31:0] g_q[0:3];wire [1:0] read_issue,last_pop;
 wire [6:0] read_address[0:1],active_row[0:1];wire [2:0] active_block[0:1];wire [4:0] read_index[0:1];
`endif
 generate for(genvar l=0;l<2;l=l+1)begin: arithmetic
  localparam LANE_BIT=(l!=0);
  wire [31:0] lane_tag=input_tag|(32'(l)<<1);
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.DUAL_PORT(0)) biases(
   .clk(clk),.read_en(child_reset && raw_valid && raw_ready),.read_address(global_column[7:1]),.read_data(bias_q[l]),
   .write_en(rst_n && bias_valid[l] && bias_ready[l]),.write_address(bias_index[l]),.write_data(bias_data[l]),.write_mask(32'hffffffff));
  fp32_add_pipe add(.clk(clk),.rst_n(child_reset),
   .s_valid(input_valid && add_s_ready[!LANE_BIT]),.s_ready(add_s_ready[l]),.s_a(input_data[l]),.s_b(bias_q[l]),.s_tag(lane_tag),.s_last(input_last),
   .m_valid(add_valid[l]),.m_ready(add_m_ready[l]),.m_data(add_data[l]),.m_tag(add_tag[l]),.m_last(add_last[l]),.m_error(add_error[l]));
  assign add_m_ready[l]=gelu_s_ready[l] && add_valid[!LANE_BIT];
  gelu_pipe activation(.clk(clk),.rst_n(child_reset),
   .s_valid((&add_valid)),.s_ready(gelu_s_ready[l]),.s_data(add_data[l]),.s_tag(add_tag[l]),.s_last(add_last[l]),
   .m_valid(gelu_valid[l]),.m_ready(g_ready && gelu_valid[!LANE_BIT]),.m_data(gelu_data[l]),.m_tag(gelu_tag[l]),.m_last(gelu_last[l]),.m_error(gelu_error[l]));
 end
 endgenerate
`ifdef KWT_G0
 assign tile_done=direct_done;
 kwt_stream_gelu_pair_adapter direct(`KWT_Q_CONNECT(shared)
  .clk(clk),.rst_n(child_reset),.epoch(epoch),.version(version),
  .p_valid(&gelu_valid),.p_ready(g_ready),.p_data(gelu_data),.p_tag(gelu_tag),.p_last(gelu_last),
  .m_valid(m_valid),.m_ready(m_ready),.m_data(m_data),.m_tag(m_tag),
  .error(direct_error),.done(direct_done),.accepted_words(words));
 always @(posedge clk)begin
  if(!rst_n)error<=0;
  else if(raw_error || direct_error || (|(gelu_valid & gelu_error)) ||
   (add_valid[0] && add_error[0]!=0) || (add_valid[1] && add_error[1]!=0))error<=1;
  if(!child_reset)begin input_valid<=0;input_tag<=0;input_last<=0;end
  else if(input_advance)begin
   input_valid<=raw_valid;
   if(raw_valid)begin
    input_data[0]<=raw_data[0];input_data[1]<=raw_data[1];
    input_tag<={epoch,version,4'h7,raw_row,global_column,1'b0};input_last<=raw_last;
   end
  end
 end
`else
 generate for(genvar b=0;b<4;b=b+1)begin: gelu_banks
  localparam BANK_PARITY=(b>=2),ELEMENT_PARITY=(b%2);
  localparam LANE=(b>=2?1:0);
  wire rd=read_issue[LANE] && read_index[LANE][0]==ELEMENT_PARITY;
  wire wr=g_fire && g_column[5]==BANK_PARITY;
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.DUAL_PORT(1)) storage(
   .clk(clk),.read_en(child_reset && rd),.read_address(read_address[LANE]),.read_data(g_q[b]),
   .write_en(child_reset && wr),.write_address({g_row[0],g_column[7:6],g_column[4:1]}),.write_data(gelu_data[ELEMENT_PARITY]),.write_mask(32'hffffffff));
 end
 for(genvar l=0;l<2;l=l+1)begin: quant_feeders
  localparam LANE_BIT=(l!=0);
  reg feeding;reg [6:0] next_row,current_row;reg [2:0] next_block,current_block;
  reg [5:0] issued;reg [1:0] used,complete,last;
  reg head,tail,pending,pending_slot,pending_parity;
  reg [31:0] data[0:1];
  wire command=enable && !error && !feeding && used==0 && next_row<99 && occupied[next_row[0]] && owner[next_row[0]]==next_row && full[next_row[0]][next_block];
  assign shared_cmd_valid[l]=command;assign shared_cmd_length[l]=32;
  assign shared_cmd_tag[l]={epoch,version,4'h8,next_row,5'b0,next_block,1'b0};
  assign shared_s_valid[l]=feeding && used!=0 && complete[head];assign shared_s_data[l]=data[head];assign shared_s_last[l]=last[head];
  wire pop=shared_s_valid[l] && shared_s_ready[l];
  assign read_issue[l]=feeding && issued<32 && (used<2 || pop);
  assign read_index[l]=issued[4:0];assign read_address[l]={current_row[0],current_block[2:1],issued[4:1]};
  assign active_row[l]=current_row;assign active_block[l]=current_block;assign last_pop[l]=pop && last[head];
  assign m_valid[l]=enable && shared_m_valid[l] && !error;assign m_data[l]=shared_m_data[l];assign m_tag[l]=shared_m_tag[l];
  assign shared_m_ready[l]=enable && m_ready[l] && !error;
  always @(posedge clk)begin
   if(!child_reset)begin
    feeding<=0;next_row<=0;current_row<=0;next_block<=3'(l);current_block<=0;issued<=0;
    used<=0;complete<=0;last<=0;head<=0;tail<=0;pending<=0;pending_slot<=0;pending_parity<=0;
   end else begin
    case({read_issue[l],pop})
     2'b10:used<=used+1'b1;
     2'b01:used<=used-1'b1;
     default:;
    endcase
    if(pop)begin complete[head]<=0;head<=!head;if(last[head])feeding<=0;end
    pending<=read_issue[l];
    if(read_issue[l])begin
     complete[tail]<=0;last[tail]<=issued==31;pending_slot<=tail;pending_parity<=issued[0];tail<=!tail;issued<=issued+1'b1;
    end
    if(pending)begin data[pending_slot]<=g_q[l*2+pending_parity];complete[pending_slot]<=1;end
    if(command && shared_cmd_ready[l])begin
     feeding<=1;current_row<=next_row;current_block<=next_block;issued<=0;
     if(next_block>=6)begin next_block<=3'(l);next_row<=next_row+1'b1;end else next_block<=next_block+2;
    end
   end
  end
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)error<=0;
  else if(raw_error || (|(gelu_valid & gelu_error)) || (add_valid[0] && add_error[0]!=0) || (add_valid[1] && add_error[1]!=0) ||
   (shared_status_valid[0] && shared_status_code[0]!=0) || (shared_status_valid[1] && shared_status_code[1]!=0))error<=1;
  if(!child_reset)begin input_valid<=0;input_tag<=0;input_last<=0;occupied<=0;words<=0;full[0]<=0;full[1]<=0;consumed[0]<=0;consumed[1]<=0;owner[0]<=0;owner[1]<=0;end
  else begin
   if(input_advance)begin
    input_valid<=raw_valid;
    if(raw_valid)begin
     input_data[0]<=raw_data[0];input_data[1]<=raw_data[1];input_tag<={epoch,version,4'h7,raw_row,global_column,1'b0};input_last<=raw_last;
    end
   end
   if(g_fire)begin
    words<=words+2;
    if(g_column==0)begin occupied[g_row[0]]<=1;owner[g_row[0]]<=g_row;consumed[g_row[0]]<=0;full[g_row[0]]<=0;end
    if(g_column[4:0]==30)full[g_row[0]][g_column[7:5]]<=1;
    if(gelu_tag[1]!=(gelu_tag[0]|2))error<=1;
   end
   for(integer slot=0;slot<2;slot=slot+1)begin
    for(integer l=0;l<2;l=l+1)if(last_pop[l] && active_row[l][0]==slot)begin consumed[slot][active_block[l]]<=1;full[slot][active_block[l]]<=0;end
    if(occupied[slot] && ((consumed[slot] |
       ((last_pop[0] && active_row[0][0]==slot)?(8'b1<<active_block[0]):8'b0) |
       ((last_pop[1] && active_row[1][0]==slot)?(8'b1<<active_block[1]):8'b0))==8'hff))occupied[slot]<=0;
   end
  end
 end
`endif
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n && !error && (raw_error || direct_error || (|(gelu_valid & gelu_error)) ||
    (add_valid[0] && add_error[0]!=0) || (add_valid[1] && add_error[1]!=0)))
  $display("AP_TILE_FFN_ERROR raw=%0d direct=%0d gelu=%b add0=%0d add1=%0d tile=%0d active=%0d row_base=%0d row_limit=%0d direct_write_row=%0d direct_write_col=%0d bad_input=%0d bad_result=%0d bad_status=%0d p_tag0=%h p_tag1=%h",raw_error,direct_error,gelu_error,add_error[0],add_error[1],tile_index,tile_active,row_base,row_limit,direct.write_row,direct.write_column,direct.bad_input,direct.bad_result,direct.bad_status,gelu_tag[0],gelu_tag[1]);
`endif
endmodule
