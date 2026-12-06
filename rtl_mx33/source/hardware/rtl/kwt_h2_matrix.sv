// Controlled two-LLMT comparison using the SAME 16-bank compressed operand
// store and five A double rows as H16. A fair dot scheduler time-multiplexes
// two physical kernels; a dot's blocks stay ordered on its assigned kernel.
module kwt_h2_matrix(
 input clk,rst_n,phase_a,
 input [4:0] cmd_valid,output [4:0] cmd_ready,input [3:0] cmd_op[0:4],input [6:0] cmd_row[0:4],
 input [7:0] cmd_epoch[0:4],input [3:0] cmd_version[0:4],input [4:0] cmd_slot,
 input a_load_valid,output a_load_ready,input [2:0] a_load_group,input a_load_slot,input [2:0] a_load_block,input [263:0] a_load_data,
 input b_load_valid,output b_load_ready,input [3:0] b_load_bank,input [6:0] b_load_address,input [263:0] b_load_data,input b_load_shadow,
 output [15:0] m_valid,input [15:0] m_ready,output [31:0] m_data[0:15],m_tag[0:15],output [15:0] m_error,
 output [4:0] row_input_done,output [4:0] active_groups,output [3:0] reserved[0:15]
);
 function automatic [3:0] blocks_for(input [2:0] g);blocks_for=g==1?4:g==4?8:2;endfunction
 function automatic [5:0] a_base(input [2:0] g);a_base=g==0?0:g==1?4:g==2?12:g==3?16:20;endfunction
 function automatic [3:0] logical_bank(input [3:0] op,input [7:0] col);
  logical_bank=op<=3?col[3:0]:op==4?{3'b0,col[0]}:op==5?2+{3'b0,col[0]}:op==6?4+{3'b0,col[0]}:op==7?6+4'(col%5):11+4'(col%5);
 endfunction
 reg [263:0] a_rows[0:35],shadow[0:1][0:7];
 reg [4:0] running;reg [3:0] op[0:4],version[0:4];reg [6:0] row[0:4];reg [7:0] epoch[0:4];reg [4:0] slot;
 reg [8:0] next_column[0:4];reg [1:0] jobs[0:4];reg [2:0] round_robin;
 reg [1:0] physical_active,all_issued,read_valid,read_last;
 reg [2:0] physical_group[0:1],next_block[0:1];reg [3:0] physical_bank[0:1],physical_blocks[0:1];
 reg [7:0] physical_column[0:1];reg [6:0] physical_bbase[0:1];reg [31:0] physical_tag[0:1],read_tag[0:1];
 reg physical_slot[0:1];reg [263:0] a_stage[0:1],shadow_stage[0:1];reg [1:0] use_shadow;
 wire [1:0] core_ready,core_valid,core_output_ready,core_error,finish,read_issue;
 wire [31:0] core_data[0:1],core_tag[0:1];wire [3:0] core_reserved[0:1],return_bank[0:1];
 wire [263:0] b_q[0:15];wire [15:0] bank_busy;
 reg [3:0] used[0:15],credit[0:15];reg [2:0] head[0:15],tail[0:15];
 reg [31:0] result_data[0:15][0:7],result_tag[0:15][0:7];reg result_error[0:15][0:7];
 wire [1:0] returns;
 reg [1:0] allocate;
 reg [2:0] allocation_group[0:1],next_rr;
 reg [7:0] allocation_column[0:1];reg [3:0] allocation_bank[0:1];
 reg [8:0] staged_column[0:4];reg [1:0] allocation_count[0:4],finish_count[0:4];
 reg [15:0] claimed;integer p,g,k,candidate;reg found;
 always @(*)begin
  claimed=bank_busy;allocate=0;next_rr=round_robin;
  for(p=0;p<2;p=p+1)if(finish[p])claimed[physical_bank[p]]=0;
  for(g=0;g<5;g=g+1)begin
   staged_column[g]=next_column[g];allocation_count[g]=0;
   finish_count[g]=2'((finish[0] && physical_group[0]==g)+(finish[1] && physical_group[1]==g));
  end
  for(p=0;p<2;p=p+1)begin
   allocation_group[p]=0;allocation_column[p]=0;allocation_bank[p]=0;found=0;
   if(!physical_active[p] || finish[p])for(k=0;k<5;k=k+1)begin
    candidate=(32'(next_rr)+k)%5;
    if(!found && running[candidate] && staged_column[candidate]<(phase_a?64:candidate==0?99:candidate==3?256:64) &&
       !claimed[logical_bank(op[candidate],staged_column[candidate][7:0])] &&
       (credit[logical_bank(op[candidate],staged_column[candidate][7:0])]<8 ||
        (m_valid[logical_bank(op[candidate],staged_column[candidate][7:0])] && m_ready[logical_bank(op[candidate],staged_column[candidate][7:0])])))begin
     found=1;allocate[p]=1;allocation_group[p]=3'(candidate);allocation_column[p]=staged_column[candidate][7:0];
     allocation_bank[p]=logical_bank(op[candidate],staged_column[candidate][7:0]);claimed[allocation_bank[p]]=1;
     staged_column[candidate]=staged_column[candidate]+1'b1;allocation_count[candidate]=allocation_count[candidate]+1'b1;
     next_rr=candidate==4?0:3'(candidate+1);
    end
   end
  end
 end
 assign active_groups=running;
 assign a_load_ready=a_load_group<5 && a_load_block<blocks_for(a_load_group) && (!running[a_load_group] || a_load_slot!=slot[a_load_group]);
 assign b_load_ready=b_load_shadow?(!(|physical_active) && (b_load_bank==2 || b_load_bank==3) && b_load_address>=120):!bank_busy[b_load_bank];
 always @(posedge clk)if(rst_n)begin
  if(a_load_valid && a_load_ready)a_rows[a_base(a_load_group)+a_load_slot*blocks_for(a_load_group)+a_load_block]<=a_load_data;
  if(b_load_valid && b_load_ready && b_load_shadow)shadow[b_load_bank-2][b_load_address-120]<=b_load_data;
 end
 generate for(genvar gg=0;gg<5;gg=gg+1)begin: groups
  assign cmd_ready[gg]=(!phase_a || gg==0) && !running[gg];
  assign row_input_done[gg]=running[gg] && next_column[gg]>=(phase_a?64:gg==0?99:gg==3?256:64) && jobs[gg]!=0 && jobs[gg]==finish_count[gg];
 end
 for(genvar b=0;b<16;b=b+1)begin: banks
  localparam BANK_ID=b;
  wire busy0=physical_active[0] && physical_bank[0]==b,busy1=physical_active[1] && physical_bank[1]==b;
  assign bank_busy[b]=busy0 || busy1;
  wire rd0=read_issue[0] && physical_bank[0]==b && !use_shadow[0];
  wire rd1=read_issue[1] && physical_bank[1]==b && !use_shadow[1];
  wire [6:0] addr=rd0?physical_bbase[0]+{4'b0,next_block[0]}:physical_bbase[1]+{4'b0,next_block[1]};
  pipeline_sram_1r1w #(.WIDTH(264),.DEPTH(128),.DUAL_PORT(0)) storage(
   .clk(clk),.read_en(rd0 || rd1),.read_address(addr),.read_data(b_q[b]),
   .write_en(rst_n && b_load_valid && b_load_ready && !b_load_shadow && b_load_bank==BANK_ID),.write_address(b_load_address),.write_data(b_load_data),.write_mask({264{1'b1}}));
  assign m_valid[b]=used[b]!=0;assign m_data[b]=result_data[b][head[b]];assign m_tag[b]=result_tag[b][head[b]];assign m_error[b]=result_error[b][head[b]];assign reserved[b]=credit[b];
  wire ret0=returns[0] && return_bank[0]==b,ret1=returns[1] && return_bank[1]==b;
  wire add0=allocate[0] && allocation_bank[0]==b,add1=allocate[1] && allocation_bank[1]==b;
  wire pop=m_valid[b] && m_ready[b];
  always @(posedge clk)begin
   if(!rst_n)begin used[b]<=0;credit[b]<=0;head[b]<=0;tail[b]<=0;end
   else begin
    used[b]<=used[b]+ret0+ret1-pop;credit[b]<=credit[b]+add0+add1-pop;
    if(pop)head[b]<=head[b]+1'b1;
    if(ret0 || ret1)begin result_data[b][tail[b]]<=ret0?core_data[0]:core_data[1];result_tag[b][tail[b]]<=ret0?core_tag[0]:core_tag[1];result_error[b][tail[b]]<=ret0?core_error[0]:core_error[1];tail[b]<=tail[b]+1'b1;end
   end
  end
`ifndef SYNTHESIS
  always @(posedge clk)if(rst_n)begin
   if(rd0 && rd1)$fatal(1,"H2 shared single-port bank collision");
   if(ret0 && ret1)$fatal(1,"H2 logical result bank double write");
   if(used[b]>8 || credit[b]>8 || used[b]>credit[b])$fatal(1,"H2 logical result credit overflow");
  end
`endif
 end
 for(genvar pp=0;pp<2;pp=pp+1)begin: kernels
  assign read_issue[pp]=physical_active[pp] && !all_issued[pp] && (!read_valid[pp] || core_ready[pp]);
  assign finish[pp]=read_valid[pp] && core_ready[pp] && read_last[pp];
  assign return_bank[pp]=logical_bank(core_tag[pp][19:16],core_tag[pp][8:1]);
  assign core_output_ready[pp]=used[return_bank[pp]]<8;
  assign returns[pp]=core_valid[pp] && core_output_ready[pp];
  wire [263:0] b=use_shadow[pp]?shadow_stage[pp]:b_q[physical_bank[pp]];
  llmt_stream dot(.clk(clk),.arithmetic_source_clk(clk),.scan_enable(1'b0),.rst_n(rst_n),.s_valid(read_valid[pp]),.s_ready(core_ready[pp]),.s_a(a_stage[pp][255:0]),.s_b(b[255:0]),.s_sa(a_stage[pp][263:256]),.s_sb(b[263:256]),.s_last(read_last[pp]),.s_tag(read_tag[pp]),
   .m_valid(core_valid[pp]),.m_ready(core_output_ready[pp]),.m_data(core_data[pp]),.m_tag(core_tag[pp]),.m_error(core_error[pp]),.reserved(core_reserved[pp]));
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)begin
   running<=0;slot<=0;round_robin<=0;physical_active<=0;all_issued<=0;read_valid<=0;read_last<=0;use_shadow<=0;
   for(integer gg=0;gg<5;gg=gg+1)begin next_column[gg]<=0;jobs[gg]<=0;op[gg]<=0;row[gg]<=0;epoch[gg]<=0;version[gg]<=0;end
   for(integer pp=0;pp<2;pp=pp+1)begin physical_group[pp]<=0;physical_bank[pp]<=0;physical_blocks[pp]<=0;next_block[pp]<=0;physical_column[pp]<=0;physical_bbase[pp]<=0;physical_slot[pp]<=0;physical_tag[pp]<=0;read_tag[pp]<=0;end
  end else begin
   round_robin<=next_rr;
   for(integer gg=0;gg<5;gg=gg+1)begin
    if(cmd_valid[gg] && cmd_ready[gg])begin
     running[gg]<=1;slot[gg]<=cmd_slot[gg];op[gg]<=cmd_op[gg];row[gg]<=cmd_row[gg];epoch[gg]<=cmd_epoch[gg];version[gg]<=cmd_version[gg];next_column[gg]<=0;jobs[gg]<=0;
    end else begin
     next_column[gg]<=staged_column[gg];jobs[gg]<=jobs[gg]+allocation_count[gg]-finish_count[gg];
     if(row_input_done[gg])running[gg]<=0;
    end
   end
   for(integer pp=0;pp<2;pp=pp+1)begin
    if(!read_valid[pp] || core_ready[pp])read_valid[pp]<=read_issue[pp];
    if(read_issue[pp])begin
     a_stage[pp]<=a_rows[a_base(physical_group[pp])+physical_slot[pp]*blocks_for(physical_group[pp])+next_block[pp]];
     read_tag[pp]<=physical_tag[pp];read_last[pp]<=next_block[pp]==physical_blocks[pp]-1;
     if(use_shadow[pp])shadow_stage[pp]<=shadow[physical_bank[pp]-2][physical_bbase[pp]-120+next_block[pp]];
     if(next_block[pp]==physical_blocks[pp]-1)all_issued[pp]<=1;else next_block[pp]<=next_block[pp]+1'b1;
    end
    if(finish[pp])physical_active[pp]<=0;
    if(allocate[pp])begin
     physical_active[pp]<=1;physical_group[pp]<=allocation_group[pp];physical_bank[pp]<=allocation_bank[pp];physical_column[pp]<=allocation_column[pp];
     physical_blocks[pp]<=blocks_for(allocation_group[pp]);physical_slot[pp]<=slot[allocation_group[pp]];next_block[pp]<=0;all_issued[pp]<=0;
     physical_tag[pp]<={epoch[allocation_group[pp]],version[allocation_group[pp]],op[allocation_group[pp]],row[allocation_group[pp]],allocation_column[pp],1'b0};
     physical_bbase[pp]<=phase_a?7'(120+(allocation_column[pp]/16)*2):7'((allocation_column[pp]/(allocation_group[pp]>=3?5:2))*blocks_for(allocation_group[pp]));
     use_shadow[pp]<=phase_a && op[allocation_group[pp]]==3 && (allocation_bank[pp]==2 || allocation_bank[pp]==3);
    end
   end
  end
 end
endmodule
