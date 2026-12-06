// Four real LLMTs; unchanged eight live operand SRAM banks; time-multiplex all columns.
// Projection Q/K: 4. V/QK: 2/2. Attention QK/PV: 2/2. Backend O/FF1/FF2: 1/2/1.
// Commands carry one row and a selected A double-buffer slot. Each dot keeps block order.
`ifndef R3_W_TILE
`define R3_W_TILE 128
`endif
module kwt_h16_matrix #(parameter W_TILE=`R3_W_TILE)(
 input scan_enable,
 input [15:0] projection_tiles_valid,
 input pipeline_backend_mode,input [7:0] backend_column_base,backend_column_count,input [3:0] projection_operation,input sequential_k_phase,input parallel_qk,input [15:0] k_projection_tiles_valid,input [6:0] k_rows_ready,
 output reg [1:0] qk_valid,input [1:0] qk_ready,output reg [1:0] qk_error,
 output reg [31:0] qk_data[0:1],qk_tag[0:1],
 output reg [15:0] k_valid,input [15:0] k_ready,output reg [15:0] k_error,
 output reg [31:0] k_data[0:15],k_tag[0:15],
`ifdef KWT_V0
 input [5:0] projection_column_base,
`endif
 input [7:0] weight_tiles_valid[0:2],backend_w2_ready,output [7:0] weight_tiles_release[0:2],
 input clk,rst_n,phase_a,
 input cache_read_valid,output cache_read_ready,input [3:0] cache_read_bank,input [6:0] cache_read_address,output [263:0] cache_read_data,
 input [4:0] cmd_valid,output [4:0] cmd_ready,
 input [3:0] cmd_op[0:4],input [6:0] cmd_row[0:4],
 input [7:0] cmd_epoch[0:4],input [3:0] cmd_version[0:4],input [4:0] cmd_slot,
 input a_load_valid,output a_load_ready,input [2:0] a_load_group,
 input a_load_slot,input [2:0] a_load_block,input [263:0] a_load_data,
 input b_load_valid,output b_load_ready,input [3:0] b_load_bank,
 input [6:0] b_load_address,input [263:0] b_load_data,input b_load_shadow,
 output [15:0] m_valid,input [15:0] m_ready,
 output [31:0] m_data[0:15],m_tag[0:15],output [15:0] m_error,
 output [4:0] row_input_done,output [4:0] active_groups,
 output [3:0] reserved[0:15]
);
`include "kwt_dedicated_bank_map.svh"

 wire [15:0] core_ready;
 wire [15:0] reserved_nonzero;
 wire [15:0] bank_read;
 wire [6:0] bank_address[0:15];
 wire [263:0] bank_data[0:15];
 wire [4:0] issue,pending,accept_pending,candidate;
 wire [15:0] issue_mask[0:4],pending_mask[0:4];
 wire [6:0] local_baddr[0:4];
 wire [263:0] a_operand[0:4];
 wire [3:0] group_op[0:4];
 wire [31:0] tags[0:4][0:15];
 reg [3:0] saved_cache_bank;
 always @(posedge clk)if(cache_read_valid && cache_read_ready)saved_cache_bank<=cache_read_bank;
 assign cache_read_data=bank_data[saved_cache_bank];
 reg [263:0] shadow[0:1][0:7];
 // Shadow weights solve the V-bank high-address overlap without another SRAM bank.
 wire shadow_busy=active_groups[0] || pending[0];
 always @(posedge clk)if(rst_n && b_load_valid && b_load_ready && b_load_shadow)
  shadow[b_load_bank-2][b_load_address-120]<=b_load_data;
 wire [4:0] group_last_block;
 wire [4:0] a_write;
 wire [4:0] a_ready;
 assign a_load_ready=a_load_group<5 && a_ready[a_load_group];
 wire [3:0] selected_bank[0:4][0:15];
 wire [6:0] selected_address[0:4][0:15];
 wire [15:0] physical_issue,physical_pending,physical_accept;
 reg [3:0] pending_bank[0:15];
 reg [15:0] pending_shadow;
 wire [15:0] physical_valid,physical_ready,physical_error;
 wire [31:0] physical_data[0:15],physical_tag[0:15];
 localparam WO_PREFETCH=0;
 // A block may dispatch in multiple slices. Each physical bank selects one
 // row locally and grants all reads of that row. Unaccepted responses pin Q.
 wire [15:0] requested_mask[0:4], issued_mask[0:4];
 wire [2:0] selected_group[0:3];
 wire [3:0] lane_request, lane_grant, load_grant_by_pair, cache_grant_by_pair;
 wire [3:0] lane_bank[0:3];
 wire [6:0] lane_address[0:3];
 wire [3:0] read_grant_by_pair[0:3];
 wire wo_hit, wo_prefetch_request, wo_prefetch_fire, wo_pending_use;
 wire [6:0] wo_prefetch_address;
 wire [263:0] wo_pending_data;
 wire load_grant=|load_grant_by_pair;
 reg [5:0] priority_mask;
 assign issue = {(|issued_mask[4]), (|issued_mask[3]), (|issued_mask[2]),
                 (|issued_mask[1]), (|issued_mask[0])};
 assign cache_read_ready = |cache_grant_by_pair;
 always @(posedge clk) begin
  if (!rst_n || priority_mask==6'b100000) priority_mask<=6'b111111;
  else priority_mask<={priority_mask[4:0],1'b0};
 end
 for (genvar lane=0; lane<4; lane++) begin : wide_requests
  wire [2:0] group_idx=selected_group[lane];
  assign lane_request[lane]=candidate[group_idx] && requested_mask[group_idx][lane];
  assign lane_bank[lane]=selected_bank[group_idx][lane];
  assign lane_address[lane]=selected_address[group_idx][lane];
  assign lane_grant[lane]=(lane==0 && wo_hit) || read_grant_by_pair[0][lane] || read_grant_by_pair[1][lane] ||
                          read_grant_by_pair[2][lane] || read_grant_by_pair[3][lane];
 end
 for (genvar group_idx=0; group_idx<5; group_idx++) begin : granted_lanes
  for (genvar lane=0; lane<4; lane++) begin : lane_grants
   assign issued_mask[group_idx][lane]=lane_grant[lane] && selected_group[lane]==group_idx;
  end
  assign issued_mask[group_idx][15:4]=0;
 end

 for (genvar pair_idx=0; pair_idx<4; pair_idx++) begin : wide_storage
  localparam EVEN=2*pair_idx, ODD=EVEN+1;
  wire [3:0] held_lane, matrix_even, matrix_odd;
  wire held=|held_lane;
  wire [5:0] want, winner;
  wire [5:0] favored=want & priority_mask;
  wire [5:0] eligible=|favored ? favored : want;
  assign winner[0]=eligible[0];
  for (genvar slot=1; slot<6; slot++) begin : priority_select
   assign winner[slot]=eligible[slot] && !(|eligible[slot-1:0]);
  end
  wire read_enable=|winner[4:0];
  wire prefetch_turn=pair_idx==0 && wo_prefetch_request && !held && !(|winner);
  wire [6:0] row_address=({7{winner[0]}} & lane_address[0]) |
                        ({7{winner[1]}} & lane_address[1]) |
                        ({7{winner[2]}} & lane_address[2]) |
                        ({7{winner[3]}} & lane_address[3]) |
                        ({7{winner[4]}} & cache_read_address) |
                        ({7{prefetch_turn}} & wo_prefetch_address);
  wire prefetch_read=pair_idx==0 && wo_prefetch_request &&
                     (prefetch_turn || (read_enable && row_address==wo_prefetch_address));
  if (pair_idx==0) assign wo_prefetch_fire=prefetch_read;
  for (genvar lane=0; lane<4; lane++) begin : matrix_requests
   assign held_lane[lane]=physical_pending[lane] && !physical_accept[lane] && !pending_shadow[lane] &&
                          pending_bank[lane][2:1]==pair_idx;
   assign want[lane]=rst_n && !held && lane_request[lane] && !(lane==0 && wo_hit) && lane_bank[lane][3:1]==pair_idx;
   wire granted=want[lane] && read_enable && lane_address[lane]==row_address;
   assign read_grant_by_pair[pair_idx][lane]=granted;
   assign matrix_even[lane]=granted && !lane_bank[lane][0];
   assign matrix_odd[lane]=granted && lane_bank[lane][0];
  end
  assign want[4]=rst_n && !held && cache_read_valid && cache_read_bank[3:1]==pair_idx;
  assign want[5]=rst_n && !held && b_load_valid && !b_load_shadow && b_load_bank[3:1]==pair_idx;
  assign cache_grant_by_pair[pair_idx]=want[4] && read_enable && cache_read_address==row_address;
  assign load_grant_by_pair[pair_idx]=winner[5];
  wire shared_even=cache_grant_by_pair[pair_idx] && !cache_read_bank[0];
  wire shared_odd=cache_grant_by_pair[pair_idx] && cache_read_bank[0];
  assign bank_address[EVEN]=row_address;
  assign bank_address[ODD]=row_address;
  assign bank_read[EVEN]=|matrix_even;
  assign bank_read[ODD]=|matrix_odd;
  kwt_operand_bank_pair pair_memory(
   .clk(clk), .rst_n(rst_n), .scan_enable(scan_enable),
   .read_enable({bank_read[ODD] || shared_odd,bank_read[EVEN] || shared_even || prefetch_read}),
   .read_address_even(bank_address[EVEN]), .read_address_odd(bank_address[ODD]),
   .read_data_even(bank_data[EVEN]), .read_data_odd(bank_data[ODD]),
   .read_held(held), .write_enable(winner[5]),
   .write_odd(b_load_bank[0]), .write_address(b_load_address), .write_data(b_load_data)
  );
 end
 for (genvar bank_idx=8; bank_idx<16; bank_idx++) begin : unused_operand_banks
  assign bank_read[bank_idx]=0;
  assign bank_address[bank_idx]=0;
  assign bank_data[bank_idx]=0;
 end
 // Wo owns logical B0 through its final accepted input. Prefetch its next
 // blocks through an otherwise unused port or an existing read of the same row.
 if (WO_PREFETCH) begin : wo_block_prefetch
  reg [1:0] valid;
  reg [5:0] line[0:1];
  reg [263:0] block_data[0:1];
  reg read_pending, use_prefetch, response_half;
  reg [6:0] read_address;
  wire [6:0] current_address=selected_address[2][0];
  wire [6:0] following_address=current_address+1'b1;
  wire current_hit=valid[current_address[0]] && line[current_address[0]]==current_address[6:1];
  wire following_hit=valid[following_address[0]] && line[following_address[0]]==following_address[6:1];
  wire response_held=use_prefetch && physical_pending[0] && !physical_accept[0];
  wire current_available=!response_held || response_half!=current_address[0];
  wire following_available=!response_held || response_half!=following_address[0];
  wire read_current=!lane_request[0] && !current_hit && current_available;
  wire read_following=!following_hit && following_available;
  wire writing_b0=b_load_valid && !b_load_shadow && b_load_bank==0;
  wire capture_current_half=read_pending && (read_address[0]==current_address[0]);
  assign wo_hit=selected_group[0]==2 && lane_request[0] && current_hit && !capture_current_half && !writing_b0;
  assign wo_prefetch_request=rst_n && !phase_a && pipeline_backend_mode && active_groups[2] &&
                             !read_pending && (read_current || read_following);
  assign wo_prefetch_address=read_current ? current_address : following_address;
  assign wo_pending_use=use_prefetch;
  assign wo_pending_data=block_data[response_half];
  always @(posedge clk)begin
   if(!rst_n)begin
    valid<=0; read_pending<=0; use_prefetch<=0; response_half<=0;
   end else begin
    read_pending<=wo_prefetch_fire;
    if(wo_prefetch_fire)read_address<=wo_prefetch_address;
    if(read_pending)begin
     block_data[read_address[0]]<=bank_data[0];
     line[read_address[0]]<=read_address[6:1];
     valid[read_address[0]]<=1;
    end
    if(lane_grant[0])begin
     use_prefetch<=wo_hit;
     if(wo_hit)response_half<=current_address[0];
    end
    if(writing_b0 && b_load_ready)valid[b_load_address[0]]<=0;
   end
  end
`ifndef SYNTHESIS
  always @(posedge clk)
   if(rst_n && read_pending && response_held && read_address[0]==response_half)
    $fatal(1,"Wo prefetch overwrote a held operand");
`endif
 end else begin : wo_direct_read
  assign wo_hit=0;
  assign wo_prefetch_request=0;
  assign wo_prefetch_address=0;
  assign wo_pending_use=0;
  assign wo_pending_data=0;
 end
 assign b_load_ready=b_load_shadow ? (!shadow_busy && (b_load_bank==2 || b_load_bank==3) && b_load_address>=120) : load_grant;
 function automatic [2:0] router_mod5(input [7:0] column);
  begin case(column)
   8'd0:router_mod5=3'd0;
   8'd1:router_mod5=3'd1;
   8'd2:router_mod5=3'd2;
   8'd3:router_mod5=3'd3;
   8'd4:router_mod5=3'd4;
   8'd5:router_mod5=3'd0;
   8'd6:router_mod5=3'd1;
   8'd7:router_mod5=3'd2;
   8'd8:router_mod5=3'd3;
   8'd9:router_mod5=3'd4;
   8'd10:router_mod5=3'd0;
   8'd11:router_mod5=3'd1;
   8'd12:router_mod5=3'd2;
   8'd13:router_mod5=3'd3;
   8'd14:router_mod5=3'd4;
   8'd15:router_mod5=3'd0;
   8'd16:router_mod5=3'd1;
   8'd17:router_mod5=3'd2;
   8'd18:router_mod5=3'd3;
   8'd19:router_mod5=3'd4;
   8'd20:router_mod5=3'd0;
   8'd21:router_mod5=3'd1;
   8'd22:router_mod5=3'd2;
   8'd23:router_mod5=3'd3;
   8'd24:router_mod5=3'd4;
   8'd25:router_mod5=3'd0;
   8'd26:router_mod5=3'd1;
   8'd27:router_mod5=3'd2;
   8'd28:router_mod5=3'd3;
   8'd29:router_mod5=3'd4;
   8'd30:router_mod5=3'd0;
   8'd31:router_mod5=3'd1;
   8'd32:router_mod5=3'd2;
   8'd33:router_mod5=3'd3;
   8'd34:router_mod5=3'd4;
   8'd35:router_mod5=3'd0;
   8'd36:router_mod5=3'd1;
   8'd37:router_mod5=3'd2;
   8'd38:router_mod5=3'd3;
   8'd39:router_mod5=3'd4;
   8'd40:router_mod5=3'd0;
   8'd41:router_mod5=3'd1;
   8'd42:router_mod5=3'd2;
   8'd43:router_mod5=3'd3;
   8'd44:router_mod5=3'd4;
   8'd45:router_mod5=3'd0;
   8'd46:router_mod5=3'd1;
   8'd47:router_mod5=3'd2;
   8'd48:router_mod5=3'd3;
   8'd49:router_mod5=3'd4;
   8'd50:router_mod5=3'd0;
   8'd51:router_mod5=3'd1;
   8'd52:router_mod5=3'd2;
   8'd53:router_mod5=3'd3;
   8'd54:router_mod5=3'd4;
   8'd55:router_mod5=3'd0;
   8'd56:router_mod5=3'd1;
   8'd57:router_mod5=3'd2;
   8'd58:router_mod5=3'd3;
   8'd59:router_mod5=3'd4;
   8'd60:router_mod5=3'd0;
   8'd61:router_mod5=3'd1;
   8'd62:router_mod5=3'd2;
   8'd63:router_mod5=3'd3;
   8'd64:router_mod5=3'd4;
   8'd65:router_mod5=3'd0;
   8'd66:router_mod5=3'd1;
   8'd67:router_mod5=3'd2;
   8'd68:router_mod5=3'd3;
   8'd69:router_mod5=3'd4;
   8'd70:router_mod5=3'd0;
   8'd71:router_mod5=3'd1;
   8'd72:router_mod5=3'd2;
   8'd73:router_mod5=3'd3;
   8'd74:router_mod5=3'd4;
   8'd75:router_mod5=3'd0;
   8'd76:router_mod5=3'd1;
   8'd77:router_mod5=3'd2;
   8'd78:router_mod5=3'd3;
   8'd79:router_mod5=3'd4;
   8'd80:router_mod5=3'd0;
   8'd81:router_mod5=3'd1;
   8'd82:router_mod5=3'd2;
   8'd83:router_mod5=3'd3;
   8'd84:router_mod5=3'd4;
   8'd85:router_mod5=3'd0;
   8'd86:router_mod5=3'd1;
   8'd87:router_mod5=3'd2;
   8'd88:router_mod5=3'd3;
   8'd89:router_mod5=3'd4;
   8'd90:router_mod5=3'd0;
   8'd91:router_mod5=3'd1;
   8'd92:router_mod5=3'd2;
   8'd93:router_mod5=3'd3;
   8'd94:router_mod5=3'd4;
   8'd95:router_mod5=3'd0;
   8'd96:router_mod5=3'd1;
   8'd97:router_mod5=3'd2;
   8'd98:router_mod5=3'd3;
   8'd99:router_mod5=3'd4;
   8'd100:router_mod5=3'd0;
   8'd101:router_mod5=3'd1;
   8'd102:router_mod5=3'd2;
   8'd103:router_mod5=3'd3;
   8'd104:router_mod5=3'd4;
   8'd105:router_mod5=3'd0;
   8'd106:router_mod5=3'd1;
   8'd107:router_mod5=3'd2;
   8'd108:router_mod5=3'd3;
   8'd109:router_mod5=3'd4;
   8'd110:router_mod5=3'd0;
   8'd111:router_mod5=3'd1;
   8'd112:router_mod5=3'd2;
   8'd113:router_mod5=3'd3;
   8'd114:router_mod5=3'd4;
   8'd115:router_mod5=3'd0;
   8'd116:router_mod5=3'd1;
   8'd117:router_mod5=3'd2;
   8'd118:router_mod5=3'd3;
   8'd119:router_mod5=3'd4;
   8'd120:router_mod5=3'd0;
   8'd121:router_mod5=3'd1;
   8'd122:router_mod5=3'd2;
   8'd123:router_mod5=3'd3;
   8'd124:router_mod5=3'd4;
   8'd125:router_mod5=3'd0;
   8'd126:router_mod5=3'd1;
   8'd127:router_mod5=3'd2;
   8'd128:router_mod5=3'd3;
   8'd129:router_mod5=3'd4;
   8'd130:router_mod5=3'd0;
   8'd131:router_mod5=3'd1;
   8'd132:router_mod5=3'd2;
   8'd133:router_mod5=3'd3;
   8'd134:router_mod5=3'd4;
   8'd135:router_mod5=3'd0;
   8'd136:router_mod5=3'd1;
   8'd137:router_mod5=3'd2;
   8'd138:router_mod5=3'd3;
   8'd139:router_mod5=3'd4;
   8'd140:router_mod5=3'd0;
   8'd141:router_mod5=3'd1;
   8'd142:router_mod5=3'd2;
   8'd143:router_mod5=3'd3;
   8'd144:router_mod5=3'd4;
   8'd145:router_mod5=3'd0;
   8'd146:router_mod5=3'd1;
   8'd147:router_mod5=3'd2;
   8'd148:router_mod5=3'd3;
   8'd149:router_mod5=3'd4;
   8'd150:router_mod5=3'd0;
   8'd151:router_mod5=3'd1;
   8'd152:router_mod5=3'd2;
   8'd153:router_mod5=3'd3;
   8'd154:router_mod5=3'd4;
   8'd155:router_mod5=3'd0;
   8'd156:router_mod5=3'd1;
   8'd157:router_mod5=3'd2;
   8'd158:router_mod5=3'd3;
   8'd159:router_mod5=3'd4;
   8'd160:router_mod5=3'd0;
   8'd161:router_mod5=3'd1;
   8'd162:router_mod5=3'd2;
   8'd163:router_mod5=3'd3;
   8'd164:router_mod5=3'd4;
   8'd165:router_mod5=3'd0;
   8'd166:router_mod5=3'd1;
   8'd167:router_mod5=3'd2;
   8'd168:router_mod5=3'd3;
   8'd169:router_mod5=3'd4;
   8'd170:router_mod5=3'd0;
   8'd171:router_mod5=3'd1;
   8'd172:router_mod5=3'd2;
   8'd173:router_mod5=3'd3;
   8'd174:router_mod5=3'd4;
   8'd175:router_mod5=3'd0;
   8'd176:router_mod5=3'd1;
   8'd177:router_mod5=3'd2;
   8'd178:router_mod5=3'd3;
   8'd179:router_mod5=3'd4;
   8'd180:router_mod5=3'd0;
   8'd181:router_mod5=3'd1;
   8'd182:router_mod5=3'd2;
   8'd183:router_mod5=3'd3;
   8'd184:router_mod5=3'd4;
   8'd185:router_mod5=3'd0;
   8'd186:router_mod5=3'd1;
   8'd187:router_mod5=3'd2;
   8'd188:router_mod5=3'd3;
   8'd189:router_mod5=3'd4;
   8'd190:router_mod5=3'd0;
   8'd191:router_mod5=3'd1;
   8'd192:router_mod5=3'd2;
   8'd193:router_mod5=3'd3;
   8'd194:router_mod5=3'd4;
   8'd195:router_mod5=3'd0;
   8'd196:router_mod5=3'd1;
   8'd197:router_mod5=3'd2;
   8'd198:router_mod5=3'd3;
   8'd199:router_mod5=3'd4;
   8'd200:router_mod5=3'd0;
   8'd201:router_mod5=3'd1;
   8'd202:router_mod5=3'd2;
   8'd203:router_mod5=3'd3;
   8'd204:router_mod5=3'd4;
   8'd205:router_mod5=3'd0;
   8'd206:router_mod5=3'd1;
   8'd207:router_mod5=3'd2;
   8'd208:router_mod5=3'd3;
   8'd209:router_mod5=3'd4;
   8'd210:router_mod5=3'd0;
   8'd211:router_mod5=3'd1;
   8'd212:router_mod5=3'd2;
   8'd213:router_mod5=3'd3;
   8'd214:router_mod5=3'd4;
   8'd215:router_mod5=3'd0;
   8'd216:router_mod5=3'd1;
   8'd217:router_mod5=3'd2;
   8'd218:router_mod5=3'd3;
   8'd219:router_mod5=3'd4;
   8'd220:router_mod5=3'd0;
   8'd221:router_mod5=3'd1;
   8'd222:router_mod5=3'd2;
   8'd223:router_mod5=3'd3;
   8'd224:router_mod5=3'd4;
   8'd225:router_mod5=3'd0;
   8'd226:router_mod5=3'd1;
   8'd227:router_mod5=3'd2;
   8'd228:router_mod5=3'd3;
   8'd229:router_mod5=3'd4;
   8'd230:router_mod5=3'd0;
   8'd231:router_mod5=3'd1;
   8'd232:router_mod5=3'd2;
   8'd233:router_mod5=3'd3;
   8'd234:router_mod5=3'd4;
   8'd235:router_mod5=3'd0;
   8'd236:router_mod5=3'd1;
   8'd237:router_mod5=3'd2;
   8'd238:router_mod5=3'd3;
   8'd239:router_mod5=3'd4;
   8'd240:router_mod5=3'd0;
   8'd241:router_mod5=3'd1;
   8'd242:router_mod5=3'd2;
   8'd243:router_mod5=3'd3;
   8'd244:router_mod5=3'd4;
   8'd245:router_mod5=3'd0;
   8'd246:router_mod5=3'd1;
   8'd247:router_mod5=3'd2;
   8'd248:router_mod5=3'd3;
   8'd249:router_mod5=3'd4;
   8'd250:router_mod5=3'd0;
   8'd251:router_mod5=3'd1;
   8'd252:router_mod5=3'd2;
   8'd253:router_mod5=3'd3;
   8'd254:router_mod5=3'd4;
   8'd255:router_mod5=3'd0;
   default:router_mod5=0;
  endcase end
 endfunction
 // Original result ports retain their column-modulo-bank convention.
 reg [15:0] routed_valid,routed_ready,routed_error;
 reg [31:0] routed_data[0:15],routed_tag[0:15];
 integer selected[0:15],k_selected[0:15],qk_selected[0:1];

 // Pure combinational tournament. Equal low16 tags retain the lower core ID.
 reg [3:0] tree_destination[0:7];wire [68:0] tree_nodes[0:33][0:14];
 function automatic [68:0] tree_min(input [68:0] left,right);
  begin
   if(!left[68])tree_min=right;
   else if(!right[68])tree_min=left;
   else if(right[47:32]<left[47:32])tree_min=right;
   else tree_min=left;
  end
 endfunction
 always @* begin
  for(integer p=0;p<8;p=p+1)begin
   case(physical_tag[p][19:16])
    1,2:tree_destination[p]={28'd0,physical_tag[p][6],physical_tag[p][3:1]};
    3:tree_destination[p]={28'd0,physical_tag[p][4:1]};
    4:tree_destination[p]={31'd0,physical_tag[p][1]};
    5:tree_destination[p]=32'd2+{31'd0,physical_tag[p][1]};
    6:tree_destination[p]=32'd4+{31'd0,physical_tag[p][1]};
    7:tree_destination[p]=32'd6+{29'd0,router_mod5(physical_tag[p][8:1])};
    8:tree_destination[p]=32'd11+{29'd0,router_mod5(physical_tag[p][8:1])};
    default:tree_destination[p]=0;
   endcase
  end
 end
 generate for(genvar channel=0;channel<34;channel=channel+1)begin: balanced_result_channels
  for(genvar p=0;p<8;p=p+1)begin: leaves
   wire kind;
   assign kind=channel<16?physical_tag[p][19:16]!=4:channel<32?1'b0:physical_tag[p][19:16]==4;
   localparam DEST=channel<16?channel:channel<32?channel-16:channel-32;
   assign tree_nodes[channel][7+p]={physical_valid[p] && kind && tree_destination[p]==DEST,3'(p),physical_error[p],physical_tag[p],physical_data[p]};
  end
  for(genvar node=0;node<7;node=node+1)begin: reduction
   assign tree_nodes[channel][node]=tree_min(tree_nodes[channel][2*node+1],tree_nodes[channel][2*node+2]);
  end
 end endgenerate
 always @* begin
  routed_valid=0;routed_error=0;k_valid=0;k_error=0;qk_valid=0;qk_error=0;
  for(integer v=0;v<16;v=v+1)begin
   routed_valid[v]=tree_nodes[v][0][68];
   routed_data[v]=tree_nodes[v][0][68]?tree_nodes[v][0][31:0]:0;
   routed_tag[v]=tree_nodes[v][0][68]?tree_nodes[v][0][63:32]:0;
   routed_error[v]=tree_nodes[v][0][68] && tree_nodes[v][0][64];
   selected[v]=tree_nodes[v][0][68]?{29'd0,tree_nodes[v][0][67:65]}:-1;
   k_valid[v]=tree_nodes[v+16][0][68];
   k_data[v]=tree_nodes[v+16][0][68]?tree_nodes[v+16][0][31:0]:0;
   k_tag[v]=tree_nodes[v+16][0][68]?tree_nodes[v+16][0][63:32]:0;
   k_error[v]=tree_nodes[v+16][0][68] && tree_nodes[v+16][0][64];
   k_selected[v]=tree_nodes[v+16][0][68]?{29'd0,tree_nodes[v+16][0][67:65]}:-1;
  end
  for(integer v=0;v<2;v=v+1)begin
   qk_valid[v]=tree_nodes[v+32][0][68];
   qk_data[v]=tree_nodes[v+32][0][68]?tree_nodes[v+32][0][31:0]:0;
   qk_tag[v]=tree_nodes[v+32][0][68]?tree_nodes[v+32][0][63:32]:0;
   qk_error[v]=tree_nodes[v+32][0][68] && tree_nodes[v+32][0][64];
   qk_selected[v]=tree_nodes[v+32][0][68]?{29'd0,tree_nodes[v+32][0][67:65]}:-1;
  end
 end
 always @* begin
  routed_ready=0;
  for(integer v=0;v<16;v=v+1)begin if(selected[v]>=0)routed_ready[selected[v]]=m_ready[v];if(k_selected[v]>=0)routed_ready[k_selected[v]]=k_ready[v];end
  for(integer v=0;v<2;v=v+1)if(qk_selected[v]>=0)routed_ready[qk_selected[v]]=qk_ready[v];
 end
 assign m_valid=routed_valid;assign m_error=routed_error;
 assign physical_ready=routed_ready;
 generate for(genvar v=0;v<16;v=v+1)begin: result_ports
  assign m_data[v]=routed_data[v];assign m_tag[v]=routed_tag[v];
 end endgenerate
 genvar g,c;
 generate for(g=0;g<5;g=g+1)begin: groups
  localparam BLOCKS=g==0?4:g==4?8:2;
  localparam FIRST=g==0?0:g==1?2:g==2?0:g==3?1:3;
  localparam STORAGE_FIRST=g==0?2:g==1?0:g==2?4:g==3?5:9;
  localparam STORAGE_WIDTH=g<2?2:g==2?1:4;
  localparam WIDTH=g==0?2:g==1?2:g==2?1:g==3?2:1;
  localparam COLUMNS=g==1?99:g==3?256:64;
  reg running,read_valid,slot;
  reg [3:0] op,version;reg [6:0] row;
  reg [7:0] epoch;
  reg [6:0] dot_index;reg [2:0] block_index;reg [7:0] backend_base,backend_columns;
`ifdef KWT_V0
  reg [5:0] column_base;
`endif
  reg last_block,final_dot;
  assign group_last_block[g]=last_block;
  localparam A_BLOCKS=g<2?8:g==4?16:4;
  reg [263:0] a_rows[0:A_BLOCKS-1],a_stage;
  reg [15:0] mask_stage, sent_mask;
  reg [31:0] tag_stage[0:15];
  wire projection=phase_a && (g==0 || (parallel_qk && g==4));
`ifdef KWT_V0
  wire narrow_v=projection && op==3;
`endif
  wire allowed=!phase_a || g==0 || g==1 || (parallel_qk && g==4);
  wire [4:0] width_now=projection?(op==3?2:4):WIDTH;
`ifdef KWT_V0
  wire [8:0] columns_now=projection?(op==3?8:64):g>=2?{1'b0,backend_columns}:COLUMNS;
  wire [8:0] column_limit=columns_now+(narrow_v?{3'b0,column_base}:!projection && g>=2?{1'b0,backend_base}:9'd0);
`else
  wire [8:0] columns_now=projection?64:COLUMNS;
  wire [8:0] column_limit=columns_now;
`endif
  wire [3:0] blocks_now=projection?2:BLOCKS;
  wire [15:0] mask_now,weight_available;
  wire [15:0] first_credit;
  wire all_ready=(core_ready | ~mask_stage)==16'hffff;
  wire advance=!read_valid || all_ready;
  reg boundary_load;
  always @* begin
   boundary_load=0;
   for(integer p=0;p<16;p=p+1)
    if(b_load_valid && !b_load_shadow && block_index==0 && requested_mask[g][p] && selected_bank[g][p]==b_load_bank)
     boundary_load=1;
  end
  // A prefetched first block owns a result credit even before the LLMT accepts
  // it. Do not pin a single-port bank behind a full result queue.
  assign candidate[g]=running && advance && (&weight_available) && !boundary_load && (block_index!=0 || (&first_credit));
  assign accept_pending[g]=read_valid && all_ready;
  assign pending[g]=read_valid;
  assign active_groups[g]=running;
  assign row_input_done[g]=accept_pending[g] && last_block && final_dot;
  assign cmd_ready[g]=allowed && !running && !read_valid;
  assign local_baddr[g]=(projection?120:0)+dot_index*blocks_now+block_index;
  assign group_op[g]=op;
  assign requested_mask[g]=mask_now & ~sent_mask;
  wire launch_complete=(sent_mask | issued_mask[g])==mask_now;
  assign issue_mask[g]=issued_mask[g];
  assign pending_mask[g]=mask_stage;
  assign a_operand[g]=a_stage;
  // A slot is released only after its last accepted block. The other slot may load.
  assign a_ready[g]=a_load_block<blocks_now && (!(running || read_valid) || a_load_slot!=slot);
  assign a_write[g]=a_load_valid && a_load_ready && a_load_group==g;
  wire a_storage_clock;
  GENERIC_CLOCKGATE_RVT a_storage_gate(.CK(clk),.E(!rst_n || a_write[g]),.SE(1'b0),.ECK(a_storage_clock));
  always @(posedge a_storage_clock)
   if(rst_n && a_write[g])a_rows[a_load_slot*blocks_now+a_load_block]<=a_load_data;

  for(c=0;c<16;c=c+1)begin: columns
   localparam LOCAL=c-FIRST;
   wire member=projection ? (op==3?c<2:c<4) : (c>=FIRST && c<FIRST+WIDTH);
`ifdef KWT_V0
   wire [8:0] column=projection ? narrow_v?column_base+c+dot_index*width_now:(c<2?c:32+c-2)+dot_index*2 : LOCAL+dot_index*WIDTH+(g>=2?int'(backend_base):0);
`else
   wire [8:0] column=projection ? c+dot_index*4 : LOCAL+dot_index*WIDTH+(g>=2?int'(backend_base):0);
`endif
   wire [8:0] local_backend_column=column-{1'b0,backend_base};
   assign selected_bank[g][c]=projection?4'(((op==3?column:((column%4)*2+(column/32)))+(op==2?4:0))%8):g==1?{1'b0,dm_k_bank(8'(int'(column)*2+int'(block_index)))}:g==0?4'(column%8):g==2?4'b0:g==3?4'(1+local_backend_column%3):4'(4+column%4);
   assign selected_address[g][c]=projection?7'((op==2?96:op==3?112:80)+(op==3?(column/8):(column%32)/4)*2+block_index):g==1?dm_k_addr(8'(int'(column)*2+int'(block_index))):g==0?7'(80+(column/8)*4+block_index):g==2?7'(column*2+block_index):g==3?7'(66+(local_backend_column/3)*2+block_index):7'((column/4)*8+block_index);
   assign mask_now[c]=member && column<column_limit;
   if(g==4)begin: ff2_tile_readiness
    // Each committed tile contains all eight K32 blocks of its columns.
    // Without a committed tile, issue stays low and the row indices hold.
    assign weight_available[c]=!member || column>=column_limit ||
      (projection?k_projection_tiles_valid[column/4]:backend_w2_ready[column[5:3]]);
   end else if(g>=2)begin: tile_readiness
    assign weight_available[c]=!member || column>=column_limit || (projection?k_projection_tiles_valid[column/4]:1'b1);
   end else if(g==0)begin: projection_tile_readiness
    assign weight_available[c]=!projection || !member || column>=column_limit || projection_tiles_valid[column/4];
   end else assign weight_available[c]=!member || column>=column_limit || column<k_rows_ready;
   assign first_credit[c]=!requested_mask[g][c] || reserved[c]<8 || (physical_valid[c] && physical_ready[c]);
   assign tags[g][c]=tag_stage[c];
   always @(posedge clk)if(issue[g])
    tag_stage[c]<={epoch,version,op,row,column[7:0],1'b0};
  end
  always @(posedge clk)begin
   if(!rst_n)begin
`ifdef KWT_V0
    column_base<=0;
`endif
    backend_base<=0;backend_columns<=0;running<=0;read_valid<=0;slot<=0;op<=0;version<=0;row<=0;epoch<=0;dot_index<=0;block_index<=0;
    last_block<=0;final_dot<=0;mask_stage<=0;sent_mask<=0;
   end else begin

    if(advance)begin
     read_valid<=issue[g];
     if(issue[g])begin
      a_stage<=a_rows[slot*blocks_now+block_index];mask_stage<=issued_mask[g];
      last_block<=block_index==blocks_now-1;
      final_dot<=launch_complete && (dot_index+1)*width_now>=columns_now;
      sent_mask<=launch_complete ? 16'b0 : sent_mask | issued_mask[g];
      if(launch_complete)begin
       if(block_index==blocks_now-1)begin
        block_index<=0;
        if((dot_index+1)*width_now>=columns_now)running<=0;
        else dot_index<=dot_index+1'b1;
       end else block_index<=block_index+1'b1;
      end
     end
    end
    if(cmd_valid[g] && cmd_ready[g])begin
`ifdef KWT_V0
     column_base<=phase_a && g==0 && cmd_op[g]==3?projection_column_base:6'd0;
`endif
     backend_base<=g==3?backend_column_base:0;backend_columns<=64;running<=1;slot<=cmd_slot[g];op<=cmd_op[g];row<=cmd_row[g];
     epoch<=cmd_epoch[g];version<=cmd_version[g];dot_index<=0;block_index<=0;
    end
   end
  end
 end
 for(c=0;c<16;c=c+1)begin: cores
  assign reserved_nonzero[c]=reserved[c]!=0;
  if(c<4)begin: active_core
   wire [2:0] CG=phase_a?(projection_operation==3?(c>=2?3'd1:3'd0):3'd0):
      pipeline_backend_mode?(c<1?3'd2:c<3?3'd3:3'd4):(c<2?3'd0:3'd1);
   assign selected_group[c]=CG;
   wire this_issue=issue[CG] && issue_mask[CG][c];
   wire this_pending=pending[CG] && pending_mask[CG][c];
   wire this_accept=accept_pending[CG];
   wire [3:0] next_bank=selected_bank[CG][c];
   wire use_shadow=1'b0;
   reg [263:0] shadow_stage;
   assign physical_issue[c]=this_issue && !use_shadow;
   assign physical_pending[c]=this_pending;
   assign physical_accept[c]=this_accept;
   always @(posedge clk)if(this_issue)begin
    pending_bank[c]<=next_bank;pending_shadow[c]<=use_shadow;
    if(use_shadow)shadow_stage<=shadow[next_bank-2][selected_address[0][c]-120];
   end
   wire [263:0] a=a_operand[CG];
   wire [263:0] b=pending_shadow[c]?shadow_stage:(c==0 && wo_pending_use)?wo_pending_data:bank_data[pending_bank[c]];
   wire dot_clk;
   wire fifo_update;
   GENERIC_CLOCKGATE_RVT core_gate(.CK(clk),.E(!rst_n || fifo_update),.SE(scan_enable),.ECK(dot_clk));
   llmt_stream #(.GATE_ARITH(1)) dot(.clk(dot_clk),.arithmetic_source_clk(clk),.scan_enable(scan_enable),.rst_n(rst_n),.s_valid(this_pending && this_accept),.s_ready(core_ready[c]),
    .s_a(a[255:0]),.s_b(b[255:0]),.s_sa(a[263:256]),.s_sb(b[263:256]),
    .s_last(group_last_block[CG]),
    .s_tag(tags[CG][c]),
    .m_valid(physical_valid[c]),.m_ready(physical_ready[c]),.m_data(physical_data[c]),.m_tag(physical_tag[c]),.m_error(physical_error[c]),.reserved(reserved[c]),.fifo_update(fifo_update));
  end else begin: removed_core
   assign physical_issue[c]=0;assign physical_pending[c]=0;assign physical_accept[c]=0;
   assign physical_valid[c]=0;assign physical_error[c]=0;assign physical_data[c]=0;assign physical_tag[c]=0;
   assign core_ready[c]=1;assign reserved[c]=0;
  end
 end endgenerate

 // Read-only lifetime events for physical SRAM and WV register observers.
`ifndef SYNTHESIS
 reg [15:0] bank_last_consume;reg [1:0] shadow_last_consume,shadow_issue;
 reg [6:0] shadow_issue_address[0:1];
 always @* begin
  bank_last_consume=0;shadow_last_consume=0;shadow_issue=0;
  shadow_issue_address[0]=120;shadow_issue_address[1]=120;
  for(integer gidx=0;gidx<5;gidx=gidx+1)
   for(integer p=0;p<8;p=p+1)begin
    if(accept_pending[gidx] && pending_mask[gidx][p] && tags[gidx][p][15:9]==98
`ifdef KWT_V0
       && (!phase_a || tags[gidx][p][19:16]!=3 || tags[gidx][p][8:1]>=56)
`endif
    )begin
     if(pending_shadow[p])shadow_last_consume[pending_bank[p]-2]=1;
     else bank_last_consume[pending_bank[p]]=1;
    end
    if(phase_a && gidx==0 && group_op[0]==3 && issue[0] && issue_mask[0][p] &&
       (selected_bank[0][p]==2 || selected_bank[0][p]==3))begin
     shadow_issue[selected_bank[0][p]-2]=1;
     shadow_issue_address[selected_bank[0][p]-2]=selected_address[0][p];
    end
   end
 end
`endif
 generate for(genvar w=0;w<3;w=w+1)begin: tile_references
  localparam G=w+2,COLS=w==1?256:64,BLOCKS_PER_COLUMN=w==2?8:2,COLS_PER_TILE=W_TILE/BLOCKS_PER_COLUMN;
  for(genvar t=0;t<8;t=t+1)begin: tiles
   localparam INITIAL_COLUMNS=t*COLS_PER_TILE>=COLS?0:(COLS-t*COLS_PER_TILE<COLS_PER_TILE?COLS-t*COLS_PER_TILE:COLS_PER_TILE);
   reg [7:0] remaining;reg [4:0] retiring;
   always @* begin
    retiring=0;
    for(integer core=0;core<16;core=core+1)
     if(!phase_a && accept_pending[G] && groups[G].last_block && tags[G][core][15:9]==98 &&
        pending_mask[G][core] && (int'(tags[G][core][8:1])/COLS_PER_TILE)==t)retiring=retiring+1'b1;
   end
   assign weight_tiles_release[w][t]=retiring!=0 && remaining==retiring;
   always @(posedge clk)begin
    if(!rst_n)remaining<=8'(INITIAL_COLUMNS);
    else if(retiring!=0)remaining<=remaining-retiring;
   end
`ifndef SYNTHESIS
   always @(posedge clk)if(rst_n && retiring>remaining)$fatal(1,"weight tile last-consumer underflow");
`endif
  end
 end endgenerate

`ifndef SYNTHESIS
 reg saved_phase;
 always @(posedge clk)begin
  saved_phase<=phase_a;
  if(rst_n && saved_phase!=phase_a && (|(active_groups & 5'b11101) || |(pending & 5'b11101) || |m_valid || |reserved_nonzero[1:0]))$fatal(1,"projection phase changed with live non-QK operands/results");
  if(rst_n && a_load_valid && a_load_group>=5)$fatal(1,"invalid A group");
 end
`endif
endmodule

`timescale 1ns/1ps
// Consecutive logical banks occupy the low and high 264 bits of each row.
// A logical read is enabled only after the matrix arbiter grants its row.
module kwt_operand_bank_pair(
    input wire clk, rst_n, scan_enable,
    input wire [1:0] read_enable,
    input wire [6:0] read_address_even, read_address_odd,
    output wire [263:0] read_data_even, read_data_odd,
    input wire read_held,
    input wire write_enable, write_odd,
    input wire [6:0] write_address,
    input wire [263:0] write_data
);
    wire rd = rst_n && (|read_enable);
    wire wr = rst_n && write_enable;
    wire [1:0] read_halves = rst_n ? read_enable : 2'b0;
    wire [1:0] write_halves = {wr && write_odd, wr && !write_odd};
    wire [1:0] access_halves = read_halves | write_halves;
    wire [6:0] address = wr ? write_address :
                         read_enable[0] ? read_address_even : read_address_odd;
    wire [527:0] mask = write_odd ? {{264{1'b1}}, 264'b0} : {264'b0, {264{1'b1}}};
    wire [2:0] word_clocks;
    wire [2:0] slice_access = {access_halves[1], |access_halves, access_halves[0]};
    for (genvar slice = 0; slice < 3; slice++) begin : slices
        GENERIC_CLOCKGATE_RVT bank_gate(.CK(clk), .E(!rst_n || slice_access[slice]),
            .SE(scan_enable), .ECK(word_clocks[slice]));
    end

    kwt_operand_pair_words memory(
        .clock(word_clocks), .address(address), .access_halves(access_halves), .write(wr),
        .data_in({2{write_data}}), .write_mask(mask), .data_out({read_data_odd,read_data_even})
    );

`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n) begin
        if (&read_enable && read_address_even != read_address_odd)
            $fatal(1, "Wide operand bank accepted different read rows");
        if (rd && wr)
            $fatal(1, "Wide operand bank accepted a read and a write");
        if (read_held && (rd || wr))
            $fatal(1, "Wide operand bank overwrote an unaccepted response");
    end
`endif
endmodule

// All 33 slices share one row. Slice 16 contains the boundary between the
// two MX33 blocks and is active whenever either block is requested.
module kwt_operand_pair_words(
    input wire [2:0] clock,
    input wire [6:0] address,
    input wire [1:0] access_halves,
    input wire write,
    input wire [527:0] data_in, write_mask,
    output wire [527:0] data_out
);
    wire [2:0] enable = {access_halves[1], |access_halves, access_halves[0]};
    for (genvar lane = 0; lane < 33; lane++) begin : lanes
        localparam SLICE_GROUP = lane < 16 ? 0 : lane == 16 ? 1 : 2;
        RAMSP128X16 memory(
            .CLK(clock[SLICE_GROUP]), .CEN(!enable[SLICE_GROUP]), .GWEN(!write),
            .WEN(~write_mask[lane*16+:16]), .A(address), .D(data_in[lane*16+:16]),
            .Q(data_out[lane*16+:16]), .EMA(3'd2), .EMAW(2'd0), .RET1N(1'b1)
        );
    end
endmodule

