// E1 integration wrapper: original DMA core plus one stream reader and R1 writer.
module encoder_e1_dma_r1_top (
    input wire clk,rst_n,input wire cmd_valid,output wire cmd_ready,input wire [31:0] cmd_desc_addr,
    input wire [1:0] cmd_priority,input wire cmd_abort,output wire busy,done_valid,
    output wire [15:0] done_desc_id,output wire done_chain,error_valid,output wire [7:0] error_code,
    output wire [15:0] error_desc_id,output wire [31:0] error_addr,output wire [15:0] completed_desc_id,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,input wire mem_rd_resp_valid,
    input wire [255:0] mem_rd_resp_data,input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire mem_wr_req_valid,input wire mem_wr_req_ready,output wire [31:0] mem_wr_req_addr,
    output wire [255:0] mem_wr_req_data,output wire [31:0] mem_wr_req_strb,output wire mem_wr_req_last,
    output wire gen_rd_valid,input wire gen_rd_ready,output wire [255:0] gen_rd_data,
    output wire [31:0] gen_rd_keep,output wire gen_rd_last,input wire gen_wr_valid,
    output wire gen_wr_ready,input wire [255:0] gen_wr_data,input wire [31:0] gen_wr_strb,input wire gen_wr_last,
    input wire [3:0] aux_rd_valid,output wire [3:0] aux_rd_ready,input wire [127:0] aux_rd_addr,
    input wire [31:0] aux_rd_tag,input wire [3:0] aux_rd_last,input wire [7:0] aux_rd_priority,
    input wire [3:0] aux_rd_credit,output wire [3:0] aux_rd_resp_valid,output wire [255:0] aux_rd_resp_data,
    output wire [7:0] aux_rd_resp_tag,output wire aux_rd_resp_last,
    input wire seq_rd_valid,output wire seq_rd_ready,input wire [31:0] seq_rd_addr,
    output wire seq_rd_resp_valid,output wire [255:0] seq_rd_resp_data,
    input wire [1:0] aux_wr_valid,output wire [1:0] aux_wr_ready,input wire [63:0] aux_wr_addr,
    input wire [511:0] aux_wr_data,input wire [63:0] aux_wr_strb,input wire [1:0] aux_wr_last,
    input wire [3:0] aux_wr_priority
);
    wire desc_req_valid,desc_req_ready,gen_req_valid,gen_req_ready,gen_req_last,gen_req_credit;
    wire [31:0] desc_req_addr,gen_req_addr;wire desc_resp_valid,gen_resp_valid,gen_resp_last;
    wire [1:0] gen_req_priority;
    wire core_wr_valid,core_wr_ready,core_wr_last;wire [31:0] core_wr_addr,core_wr_strb;
    wire [255:0] core_wr_data;wire [1:0] core_wr_priority;
    wire [6:0] rd_valid,rd_ready,rd_last,rd_grant;
    assign rd_valid={seq_rd_valid,aux_rd_valid,gen_req_valid,desc_req_valid};
    assign rd_last={1'b0,aux_rd_last,gen_req_last,1'b0};
    wire [223:0] rd_addr={seq_rd_addr,aux_rd_addr,gen_req_addr,desc_req_addr};
    wire [55:0] rd_tag={8'd0,aux_rd_tag,8'd0,8'd0};
    wire [13:0] rd_priority={2'd0,aux_rd_priority,gen_req_priority,2'd0};
    wire [6:0] rd_credit={1'b1,aux_rd_credit,gen_req_credit,1'b1};
    assign desc_req_ready=rd_ready[0];assign gen_req_ready=rd_ready[1];assign aux_rd_ready=rd_ready[5:2];
    assign seq_rd_ready=rd_ready[6];
    assign desc_resp_valid=mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==0;
    assign gen_resp_valid=mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==1;
    assign gen_resp_last=mem_rd_resp_tag[3];
    assign seq_rd_resp_valid=mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==6;
    assign seq_rd_resp_data=mem_rd_resp_data;
    assign aux_rd_resp_valid={mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==5,
        mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==4,mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==3,
        mem_rd_resp_valid&&mem_rd_resp_tag[2:0]==2};
    assign aux_rd_resp_data=mem_rd_resp_data;assign aux_rd_resp_tag=mem_rd_resp_tag;assign aux_rd_resp_last=mem_rd_resp_last;
    encoder_e1_read_arbiter u_read_arbiter(.clk(clk),.rst_n(rst_n),.req_valid(rd_valid),.req_ready(rd_ready),
        .req_addr(rd_addr),.req_tag(rd_tag),.req_last(rd_last),.req_priority(rd_priority),.req_credit(rd_credit),
        .mem_req_valid(mem_rd_req_valid),.mem_req_ready(mem_rd_req_ready),.mem_req_addr(mem_rd_req_addr),
        .mem_req_tag(mem_rd_req_tag),.mem_req_last(mem_rd_req_last),.grant_onehot(rd_grant));
    wire [4:0] wr_valid,wr_ready,wr_last,wr_grant;
    assign wr_valid={2'b00,aux_wr_valid,core_wr_valid};
    assign wr_last={2'b00,aux_wr_last,core_wr_last};
    wire [159:0] wr_addr={64'd0,aux_wr_addr,core_wr_addr};
    wire [159:0] wr_strb={64'd0,aux_wr_strb,core_wr_strb};
    wire [1279:0] wr_data={512'd0,aux_wr_data,core_wr_data};
    wire [9:0] wr_priority={4'd0,aux_wr_priority,core_wr_priority};
    assign core_wr_ready=wr_ready[0];assign aux_wr_ready=wr_ready[2:1];
    encoder_e1_write_arbiter u_write_arbiter(.clk(clk),.rst_n(rst_n),.req_valid(wr_valid),.req_ready(wr_ready),
        .req_addr(wr_addr),.req_data(wr_data),.req_strb(wr_strb),.req_last(wr_last),.req_priority(wr_priority),
        .mem_req_valid(mem_wr_req_valid),.mem_req_ready(mem_wr_req_ready),.mem_req_addr(mem_wr_req_addr),
        .mem_req_data(mem_wr_req_data),.mem_req_strb(mem_wr_req_strb),.mem_req_last(mem_wr_req_last),.grant_onehot(wr_grant));
    dma_core u_core(.clk(clk),.rst_n(rst_n),.cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_desc_addr(cmd_desc_addr),
        .cmd_priority(cmd_priority),.cmd_abort(cmd_abort),.busy(busy),.done_valid(done_valid),.done_desc_id(done_desc_id),
        .done_chain(done_chain),.error_valid(error_valid),.error_code(error_code),.error_desc_id(error_desc_id),
        .error_addr(error_addr),.completed_desc_id(completed_desc_id),.desc_rd_req_valid(desc_req_valid),
        .desc_rd_req_ready(desc_req_ready),.desc_rd_req_addr(desc_req_addr),.desc_rd_resp_valid(desc_resp_valid),
        .desc_rd_resp_data(mem_rd_resp_data),.gen_rd_req_valid(gen_req_valid),.gen_rd_req_ready(gen_req_ready),
        .gen_rd_req_addr(gen_req_addr),.gen_rd_req_last(gen_req_last),.gen_rd_req_priority(gen_req_priority),
        .gen_rd_req_credit(gen_req_credit),.gen_rd_resp_valid(gen_resp_valid),.gen_rd_resp_data(mem_rd_resp_data),
        .gen_rd_resp_last(gen_resp_last),.gen_rd_valid(gen_rd_valid),.gen_rd_ready(gen_rd_ready),
        .gen_rd_data(gen_rd_data),.gen_rd_keep(gen_rd_keep),.gen_rd_last(gen_rd_last),
        .gen_wr_req_valid(core_wr_valid),.gen_wr_req_ready(core_wr_ready),.gen_wr_req_addr(core_wr_addr),
        .gen_wr_req_data(core_wr_data),.gen_wr_req_strb(core_wr_strb),.gen_wr_req_last(core_wr_last),
        .gen_wr_req_priority(core_wr_priority),.gen_wr_valid(gen_wr_valid),.gen_wr_ready(gen_wr_ready),
        .gen_wr_data(gen_wr_data),.gen_wr_strb(gen_wr_strb),.gen_wr_last(gen_wr_last));
endmodule
