// Two rows striped by producing core. Each TP bank has one physical read and
// one physical write port; consecutive read columns choose different banks.
// Matrix result FIFOs retain the third row until its slot's last consumer.
module kwt_tile_matrix_rows #(
 parameter CORES=2,COLUMNS=99,OUTPUTS=1,OP=4,
 parameter PER_CORE=(COLUMNS+CORES-1)/CORES
)(
input lease_rvalid,input [2:0] lease_rbank,input [6:0] lease_raddress,output lease_rready,output [31:0] lease_rdata,
 input lease_wvalid,input [2:0] lease_wbank,input [6:0] lease_waddress,input [31:0] lease_wdata,output lease_wready,
 input clk,rst_n,input [6:0] row_base,row_limit,input [7:0] epoch,input [3:0] version,
 input [CORES-1:0] s_valid,output [CORES-1:0] s_ready,
 input [31:0] s_data[0:CORES-1],s_tag[0:CORES-1],input [CORES-1:0] s_error,
 output m_valid,input m_ready,output [31:0] m_data[0:OUTPUTS-1],
 output [6:0] m_row,output [7:0] m_column,output m_last,
 output reg error,output [6:0] rows_retired
);
 reg [6:0] write_row[0:CORES-1],read_row,retired;
 reg [6:0] write_index[0:CORES-1];
 reg [1:0] occupied[0:CORES-1],full[0:CORES-1];
 reg [6:0] owner[0:CORES-1][0:1];
 reg reading;reg [8:0] issue_column;
 reg [1:0] used,complete,last;
 reg head,tail,pending,pending_slot;
 reg [31:0] data[0:1][0:OUTPUTS-1];
 reg [6:0] out_row[0:1];reg [7:0] out_column[0:1];
 reg [2:0] pending_bank[0:OUTPUTS-1];
wire [CORES-1:0] lease_read_ready,lease_write_ready;
 reg [2:0] lease_saved_bank;
 wire lease_rfire=lease_rvalid && lease_rready,lease_wfire=lease_wvalid && lease_wready;
 assign lease_rready=lease_rbank<CORES && lease_read_ready[lease_rbank];
 assign lease_wready=lease_wbank<CORES && lease_write_ready[lease_wbank];
 assign lease_rdata=bank_data[lease_saved_bank];
 always @(posedge clk)if(lease_rfire)lease_saved_bank<=lease_rbank;
 wire [CORES-1:0] available;
 wire [31:0] bank_data[0:CORES-1];
 assign m_valid=used!=0 && complete[head] && !error;
 assign m_row=out_row[head];assign m_column=out_column[head];assign m_last=last[head];
 assign rows_retired=retired;
 wire pop=m_valid && m_ready;
 wire issue=reading && issue_column<COLUMNS && (used<2 || pop) && !error;
 wire start_read=!reading && used==0 && read_row<row_limit && (&available) && !error;
 generate for(genvar o=0;o<OUTPUTS;o=o+1)begin: outputs
  assign m_data[o]=data[head][o];
 end
 for(genvar c=0;c<CORES;c=c+1)begin: banks
  localparam COUNT=(COLUMNS-1-c)/CORES+1;
  wire slot=write_row[c][0];
  wire [6:0] tag_row=s_tag[c][15:9];
  wire [7:0] tag_column=s_tag[c][8:1];
  wire tag_ok=s_tag[c][31:24]==epoch && s_tag[c][23:20]==version &&
              s_tag[c][19:16]==OP && tag_row==write_row[c] &&
              tag_column==write_index[c]*CORES+c && !s_tag[c][0];
  assign s_ready[c]=!error && write_row[c]<row_limit &&
       (!occupied[c][slot] || (!full[c][slot] && owner[c][slot]==write_row[c]));
  wire push=s_valid[c] && s_ready[c];
  assign available[c]=full[c][read_row[0]] && owner[c][read_row[0]]==read_row;
  reg rd;reg [6:0] address;
  always @(*)begin
   rd=0;address=0;
   for(integer lane=0;lane<OUTPUTS;lane=lane+1)begin
    if(issue && (issue_column+lane)%CORES==c)begin
     rd=1;address=7'(read_row[0]*PER_CORE+(issue_column+lane)/CORES);
    end
   end
  end
  wire normal_read=rst_n && rd;
  wire normal_write=rst_n && push && tag_ok && !s_error[c];
  assign lease_read_ready[c]=!normal_read;assign lease_write_ready[c]=!normal_write;
  wire leased_read=lease_rfire && lease_rbank==c;
  wire leased_write=lease_wfire && lease_wbank==c;
  // DEPTH128 exposes padding in the SAME two TP128x16 physical macros.
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(128),.ADDR_W(7),.DUAL_PORT(1)) memory(
   .clk(clk),.read_en(normal_read || leased_read),.read_address(leased_read?lease_raddress:address),.read_data(bank_data[c]),
   .write_en(normal_write || leased_write),
   .write_address(leased_write?lease_waddress:7'(slot*PER_CORE+write_index[c])),
   .write_data(leased_write?lease_wdata:s_data[c]),.write_mask(32'hffffffff));
`ifndef SYNTHESIS
  always @(posedge clk)if(OP==7 && ((leased_read && lease_raddress<2*PER_CORE) || (leased_write && lease_waddress<2*PER_CORE)))$fatal(1,"H lease entered live FF1 reorder prefix");
`endif
  always @(posedge clk)begin
   if(!rst_n)begin
    write_row[c]<=row_base;write_index[c]<=0;occupied[c]<=0;full[c]<=0;
    owner[c][0]<=0;owner[c][1]<=0;
   end else begin
    if(pop && m_last)begin occupied[c][m_row[0]]<=0;full[c][m_row[0]]<=0;end
    if(push && tag_ok && !s_error[c])begin
     occupied[c][slot]<=1;owner[c][slot]<=write_row[c];
     if(write_index[c]==COUNT-1)begin
      full[c][slot]<=1;write_row[c]<=write_row[c]+1'b1;write_index[c]<=0;
     end else write_index[c]<=write_index[c]+1'b1;
    end
   end
  end
`ifndef SYNTHESIS
  always @(posedge clk)if(rst_n && rd && push && address==7'(slot*PER_CORE+write_index[c]))
   $fatal(1,"matrix row SRAM same-address read/write");
`endif
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)begin
   read_row<=row_base;retired<=0;reading<=0;issue_column<=0;used<=0;complete<=0;last<=0;
   head<=0;tail<=0;pending<=0;pending_slot<=0;error<=0;
  end else begin
   case({issue,pop})
    2'b10:used<=used+1'b1;
    2'b01:used<=used-1'b1;
    default:;
   endcase
   if(pop)begin
    complete[head]<=0;head<=!head;
    if(m_last)begin read_row<=read_row+1'b1;retired<=retired+1'b1;end
   end
   pending<=issue;
   if(issue)begin
    out_row[tail]<=read_row;out_column[tail]<=issue_column[7:0];last[tail]<=issue_column+OUTPUTS>=COLUMNS;
    complete[tail]<=0;pending_slot<=tail;tail<=!tail;
    for(integer lane=0;lane<OUTPUTS;lane=lane+1)pending_bank[lane]<=3'((issue_column+lane)%CORES);
    if(issue_column+OUTPUTS>=COLUMNS)reading<=0;
    else issue_column<=issue_column+OUTPUTS;
   end
   if(pending)begin
    complete[pending_slot]<=1;
    for(integer lane=0;lane<OUTPUTS;lane=lane+1)data[pending_slot][lane]<=bank_data[pending_bank[lane]];
   end
   if(start_read)begin reading<=1;issue_column<=0;end
   for(integer c=0;c<CORES;c=c+1)if(s_valid[c] && s_ready[c] &&
     (s_error[c] || s_tag[c][31:24]!=epoch || s_tag[c][23:20]!=version ||
      s_tag[c][19:16]!=OP || s_tag[c][15:9]!=write_row[c] ||
      s_tag[c][8:1]!=write_index[c]*CORES+c || s_tag[c][0]))error<=1;
  end
 end
`ifndef SYNTHESIS
 initial if(CORES<2 || CORES>5 || OUTPUTS<1 || OUTPUTS>2 || OUTPUTS>CORES || COLUMNS%OUTPUTS!=0 || 2*PER_CORE>128)
  $fatal(1,"invalid matrix row bank geometry");
 always @(posedge clk)if(rst_n && used>2)$fatal(1,"matrix row read credits exceeded");
`endif
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)for(integer c=0;c<CORES;c=c+1)
  if(s_valid[c] && s_ready[c] && (s_error[c] || s_tag[c][31:24]!=epoch || s_tag[c][23:20]!=version ||
     s_tag[c][19:16]!=OP || s_tag[c][15:9]!=write_row[c] || s_tag[c][8:1]!=write_index[c]*CORES+c || s_tag[c][0]))
   $display("AP_TILE_RAW_ERROR port=%0d tag=%h expected_row=%0d expected_col=%0d result_error=%0d row_base=%0d row_limit=%0d",c,s_tag[c],write_row[c],write_index[c]*CORES+c,s_error[c],row_base,row_limit);
`endif
endmodule
