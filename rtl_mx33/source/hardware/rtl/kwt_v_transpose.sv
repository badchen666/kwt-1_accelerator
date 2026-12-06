// V[99,64] FP32 -> V^T[64,4,32] MXFP8. Two quantizers are reused from the four-lane pool.
module kwt_v_transpose(
`ifdef KWT_V1
 output [1:0] v_cmd_context[0:1],v_s_context[0:1],output [4:0] v_s_index[0:1],
`endif
 input vy_owner,vy_read_en,vy_write_en,
 input [9:0] vy_read_address,vy_write_address,input [31:0] vy_write_data,
 output [31:0] vy_read_data,

`ifdef KWT_SHARED_QUANT_POOL
`include "kwt_shared_quant_ports.svh"
`endif

 input clk,rst_n,start_valid,output start_ready,input [15:0] start_tag,input cancel,
 input [1:0] s_valid,output [1:0] s_ready,input [31:0] s_data[0:1],
 input [6:0] s_row[0:1],input [5:0] s_column[0:1],
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg busy,output reg done,output reg [1:0] error
);
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_s_data_hi[0]=0;assign shared_s_data_hi[1]=0;
`endif
`ifdef KWT_V1
`include "kwt_v1_transpose.svh"
`elsif KWT_V0
`include "kwt_v0_transpose.svh"
`else
 reg [15:0] tag;
 reg [2:0] allocate_frame,read_frame;
 reg [4:0] read_pair;
 reg [11:0] written[0:1];reg [8:0] results,statuses;
 wire child_reset=rst_n && busy && !cancel;
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_reset_n=child_reset;
 assign shared_status_ready=2'b11;
`endif
 wire alloc_ready,read_ready,tile_valid,tile_last,tile_fault;
 wire [1:0] write_ready,tile_owners;
 wire [31:0] tile_data[0:1],tile_tag;
 wire [4:0] tile_pair,tile_token;wire [5:0] tile_length;
 wire [1:0] write_tile={written[1][10],written[0][10]};
 wire [1:0] legal;
 generate for(genvar l=0;l<2;l=l+1)begin: source_order
  assign legal[l]=s_row[l]==written[l][11:5] && s_column[l]=={written[l][4:0],1'(l)};
  assign s_ready[l]=busy && written[l]<3168 && legal[l] && write_ready[l];
 end endgenerate
 wire [1:0] write_fire=s_valid & s_ready;
 wire [1:0] q_command_ready,q_input_ready,q_output_valid,q_status_valid;
 wire [1:0] q_status_code[0:1];wire [31:0] q_status_tag[0:1];
 reg feeding;
`ifdef KWT_S0
 reg [1:0] command_accepted,scalar_accepted;
 wire [1:0] command_valid,scalar_valid;
 wire [1:0] command_fire=command_valid & q_command_ready,scalar_fire=scalar_valid & q_input_ready;
 wire command=tile_valid && tile_token==0 && !feeding && (&(command_accepted | command_fire));
 wire tile_ready=feeding && (&(scalar_accepted | scalar_fire));
`else
 wire command=tile_valid && tile_token==0 && !feeding && (&q_command_ready);
 wire tile_ready=feeding && (&q_input_ready);
`endif
 wire read_command=busy && read_frame<4;
 kwt_v_tile tiles(.vy_owner(vy_owner),.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),.clk(clk),.rst_n(child_reset),
  .alloc_valid(busy && allocate_frame<4),.alloc_ready(alloc_ready),.alloc_slot(allocate_frame[0]),
  .alloc_rows(allocate_frame==3?6'd3:6'd32),.alloc_tag({tag,allocate_frame[1:0],14'b0}),
  .w_valid(write_fire),.w_ready(write_ready),.w_tile(write_tile),.w_data(s_data),
  .cmd_valid(read_command),.cmd_ready(read_ready),.cmd_tile(read_frame[0]),.cmd_pair(read_pair),
  .m_valid(tile_valid),.m_ready(tile_ready),.m_data(tile_data),.m_tag(tile_tag),
  .m_pair(tile_pair),.m_token(tile_token),.m_length(tile_length),.m_last(tile_last),.owned_tiles(tile_owners),.fault(tile_fault));
 generate for(genvar l=0;l<2;l=l+1)begin: quantizers
`ifdef KWT_S0
  assign command_valid[l]=child_reset && tile_valid && tile_token==0 && !feeding && !command_accepted[l];
  assign scalar_valid[l]=child_reset && tile_valid && feeding && !scalar_accepted[l];
`endif
`ifdef KWT_SHARED_QUANT_POOL
`ifdef KWT_S0
  assign shared_cmd_valid[l]=command_valid[l];
`else
  assign shared_cmd_valid[l]=command;
`endif
  assign q_command_ready[l]=shared_cmd_ready[l];
  assign shared_cmd_length[l]=tile_length;
  assign shared_cmd_tag[l]={tile_tag[31:14],tile_pair,1'(l),8'b0};
`ifdef KWT_S0
  assign shared_s_valid[l]=scalar_valid[l];
`else
  assign shared_s_valid[l]=tile_valid && feeding && q_input_ready[1-l];
`endif
  assign q_input_ready[l]=shared_s_ready[l];
  assign shared_s_data[l]=tile_data[l];assign shared_s_last[l]=tile_last;
  assign q_output_valid[l]=shared_m_valid[l];assign m_data[l]=shared_m_data[l];assign m_tag[l]=shared_m_tag[l];
  assign shared_m_ready[l]=m_ready[l] && busy;
  assign q_status_valid[l]=shared_status_valid[l];assign q_status_code[l]=shared_status_code[l];assign q_status_tag[l]=shared_status_tag[l];
`else
  kwt_quant_block quant(.clk(clk),.rst_n(child_reset),
`ifdef KWT_S0
   .cmd_valid(command_valid[l]),
`else
   .cmd_valid(command),
`endif
   .cmd_ready(q_command_ready[l]),
   .cmd_length(tile_length),.cmd_tag({tile_tag[31:14],tile_pair,1'(l),8'b0}),
`ifdef KWT_S0
   .s_valid(scalar_valid[l]),
`else
   .s_valid(tile_valid && feeding && q_input_ready[1-l]),
`endif
   .s_ready(q_input_ready[l]),.s_data(tile_data[l]),.s_last(tile_last),
   .m_valid(q_output_valid[l]),.m_ready(m_ready[l] && busy),.m_data(m_data[l]),.m_tag(m_tag[l]),
   .status_valid(q_status_valid[l]),.status_ready(1'b1),.status_code(q_status_code[l]),.status_tag(q_status_tag[l]));
`endif
  assign m_valid[l]=q_output_valid[l] && busy;
 end endgenerate
 assign start_ready=!busy;
 always @(posedge clk)begin
  if(!rst_n)begin busy<=0;done<=0;error<=0;tag<=0;allocate_frame<=0;read_frame<=0;read_pair<=0;written[0]<=0;written[1]<=0;results<=0;statuses<=0;feeding<=0;
`ifdef KWT_S0
   command_accepted<=0;scalar_accepted<=0;
`endif
  end
  else begin
   done<=0;
   if(start_valid && start_ready)begin
    busy<=1;error<=0;tag<=start_tag;allocate_frame<=0;read_frame<=0;read_pair<=0;written[0]<=0;written[1]<=0;results<=0;statuses<=0;feeding<=0;
`ifdef KWT_S0
    command_accepted<=0;scalar_accepted<=0;
`endif
   end else if(busy)begin
    if(allocate_frame<4 && alloc_ready)allocate_frame<=allocate_frame+1'b1;
    if(read_command && read_ready)begin
     if(read_pair==31)begin read_pair<=0;read_frame<=read_frame+1'b1;end else read_pair<=read_pair+1'b1;
    end
    for(integer l=0;l<2;l=l+1)if(write_fire[l])written[l]<=written[l]+1'b1;
`ifdef KWT_S0
    if(!feeding)command_accepted<=command_accepted | command_fire;
    if(command)begin feeding<=1;command_accepted<=0;scalar_accepted<=0;end
    if(feeding)scalar_accepted<=scalar_accepted | scalar_fire;
    if(tile_valid && tile_ready)begin scalar_accepted<=0;if(tile_last)feeding<=0;end
`else
    if(command)feeding<=1;
    if(tile_valid && tile_ready && tile_last)feeding<=0;
`endif
    results<=results+(m_valid[0] && m_ready[0])+(m_valid[1] && m_ready[1]);
    statuses<=statuses+q_status_valid[0]+q_status_valid[1];
    if(results==256 && statuses==256)begin busy<=0;done<=1;end
    if(tile_fault || (q_status_valid[0] && q_status_code[0]!=0) || (q_status_valid[1] && q_status_code[1]!=0))begin busy<=0;done<=1;error<=2;end
    if((s_valid[0] && written[0]<3168 && !legal[0]) || (s_valid[1] && written[1]<3168 && !legal[1]))begin busy<=0;done<=1;error<=1;end
    if(cancel)begin busy<=0;done<=1;error<=3;end
   end
  end
 end
`endif
endmodule
