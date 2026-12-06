wire hpr_valid,hpr_ready,hpw_valid,hpw_ready;
wire [9:0] hpr_address,hpw_address;wire [31:0] hpr_data,hpw_data;
wire hp_valid=hpr_valid || hpw_valid;wire hp_ready=(!hpr_valid || hpr_ready) && (!hpw_valid || hpw_ready);wire hp_write=hpw_valid;
wire hscore_rvalid,hscore_rready,hscore_wvalid,hscore_wready;
wire [2:0] hscore_rbank,hscore_wbank;wire [6:0] hscore_raddress,hscore_waddress;wire [31:0] hscore_rdata,hscore_wdata;
wire hff_rvalid,hff_rready,hff_wvalid,hff_wready;
wire [2:0] hff_rbank,hff_wbank;wire [6:0] hff_raddress,hff_waddress;wire [31:0] hff_rdata,hff_wdata;
wire htail_wvalid,htail_index,htail_ready;wire [31:0] htail_wdata,htail_data[0:1];
kwt_retired_h_payload_dual H_store(.clk(clk),.rst_n(child_reset),.enable(backend_mode),
.r_valid(hpr_valid),.r_ready(hpr_ready),.r_address(hpr_address),.r_data(hpr_data),.w_valid(hpw_valid),.w_ready(hpw_ready),.w_address(hpw_address),.w_data(hpw_data),
.score_rvalid(hscore_rvalid),.score_rbank(hscore_rbank),.score_raddress(hscore_raddress),.score_rready(hscore_rready),.score_rdata(hscore_rdata),.score_wvalid(hscore_wvalid),.score_wbank(hscore_wbank),.score_waddress(hscore_waddress),.score_wdata(hscore_wdata),.score_wready(hscore_wready),
.ff_rvalid(hff_rvalid),.ff_rbank(hff_rbank),.ff_raddress(hff_raddress),.ff_rready(hff_rready),.ff_rdata(hff_rdata),.ff_wvalid(hff_wvalid),.ff_wbank(hff_wbank),.ff_waddress(hff_waddress),.ff_wdata(hff_wdata),.ff_wready(hff_wready),
.score_tail_wvalid(htail_wvalid),.score_tail_index(htail_index),.score_tail_wdata(htail_wdata),.score_tail_ready(htail_ready),.score_tail_data(htail_data));
`ifndef SYNTHESIS
always @(posedge clk)if(child_reset && hp_valid && (!backend_mode || !htail_ready))$fatal(1,"dual H lease preceded Score/P/PV drain");
`endif
