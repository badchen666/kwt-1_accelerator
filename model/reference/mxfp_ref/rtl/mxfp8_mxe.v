module mxfp8_mxe (
    input       clk,
    input       rst_n,
    input       valid_in,
    input       last_in,
    input       row_reuse_en,
    input       mxe_calc_done,

    // 1*mxfp8 输入数据
    input  [32*8-1:0]       data_in,
    input  [7:0]            scale_data_in,
    // 16*mxfp8 输入权重
    input  [16*32*8-1:0]    weight_in,
    input  [16*8-1:0]       scale_weight_in,
    //
    output [16*32-1:0]      data_out,
    output reg              valid_out
);
//状态机设计
localparam S_IDLE        = 2'b00;
localparam S_STREAM_LOAD = 2'b01;
localparam S_STREAM_REUSE= 2'b10;
localparam S_SWITCH_TILE = 2'b11;

localparam LLMT_NUM      = 16;
localparam BLOCK_FP8_NUM = 32;
localparam DATA_W        = BLOCK_FP8_NUM * 8;
localparam SCALE_W       = 8;
localparam LLMT_OUT_W    = 32;
localparam ROWBUF_ADDR_W = 7; // 128行，每行32字节
localparam ROWBUF_W      = SCALE_W + DATA_W;

reg [1:0] current_state, next_state;

//llmt相关信号
wire issue_valid;
wire issue_last;
wire [DATA_W-1:0] issue_data;
wire [7:0] issue_scale_data;
wire [LLMT_NUM * DATA_W - 1:0] issue_weight;
wire [LLMT_NUM * SCALE_W - 1:0] issue_scale_weight;
wire [LLMT_NUM * LLMT_OUT_W - 1:0] llmt_data_out_bus;
wire [LLMT_NUM - 1:0] llmt_valid_out;

reg                     issue_valid_r;
reg                     issue_last_r;
reg [DATA_W-1:0]        issue_data_r;
reg [SCALE_W-1:0]       issue_scale_data_r;
reg [LLMT_NUM*DATA_W-1:0] issue_weight_r;
reg [LLMT_NUM*SCALE_W-1:0] issue_scale_weight_r;
//weights 乒乓buffer相关信号
reg [LLMT_NUM - 1:0] weight_csb_bank0;
reg [LLMT_NUM - 1:0] weight_web_bank0;
reg [LLMT_NUM - 1:0] weight_csb_bank1;
reg [LLMT_NUM - 1:0] weight_web_bank1;
wire [LLMT_NUM * (SCALE_W + DATA_W) - 1:0] weight_dout_bank0;
wire [LLMT_NUM * (SCALE_W + DATA_W) - 1:0] weight_dout_bank1;
// 状态机相关信号
wire enter_load_fire;
wire enter_reuse_fire;
wire stream_load_fire;
wire stream_reuse_fire;

wire stream_fire;
wire load_fire;
wire reuse_fire;
wire reuse_stream_done;


reg                     rowbuf_csb;
reg                     rowbuf_web;
reg [ROWBUF_ADDR_W-1:0] rowbuf_addr;
reg [ROWBUF_W-1:0]      rowbuf_din;
reg [ROWBUF_ADDR_W-1:0] rowbuf_wr_addr;
reg [ROWBUF_ADDR_W-1:0] rowbuf_rd_addr;
reg [ROWBUF_ADDR_W-1:0] rowbuf_block_count;
reg                     rowbuf_valid;

wire [ROWBUF_W-1:0]     rowbuf_dout;
wire                    rowbuf_write_fire;
wire                    rowbuf_read_fire;

reg                     stream_fire_d1;
reg                     weight_bank_sel_d1;
wire [LLMT_NUM*(SCALE_W + DATA_W)-1:0] selected_weight_dout;

reg                     weight_bank_sel; // 0: bank0写入，bank1读取；1: bank1写入，bank0读取

// 数据流管线寄存器
reg [DATA_W-1:0] data_pipe_d1;
reg [7:0] scale_data_pipe_d1;
reg last_pipe_d1;
reg [LLMT_NUM*DATA_W-1:0] weight_pipe_d1;
reg [LLMT_NUM*SCALE_W-1:0] scale_weight_pipe_d1;
reg load_fire_d1;
reg reuse_fire_d1;
reg rowbuf_last_d1;

// llmt输入数据准备
assign issue_valid        = issue_valid_r;
assign issue_last         = issue_last_r;
assign issue_data         = issue_data_r;
assign issue_scale_data   = issue_scale_data_r;
assign issue_weight       = issue_weight_r;
assign issue_scale_weight = issue_scale_weight_r;
assign data_out           = llmt_data_out_bus;

// enter_load_fire：从 idle 进入首轮流模式时，首拍就接收
// stream_load_fire：正常首轮流模式持续接收
// stream_reuse_fire：复用模式持续接收
assign enter_load_fire  = ((current_state == S_IDLE) || (current_state == S_SWITCH_TILE))
                        && valid_in && !row_reuse_en;
assign enter_reuse_fire = (current_state == S_SWITCH_TILE)
                        && valid_in && row_reuse_en;
assign stream_load_fire = (current_state == S_STREAM_LOAD)  && valid_in;
assign stream_reuse_fire= (current_state == S_STREAM_REUSE) && valid_in;
// 当前状态是否发射了一个block
assign stream_fire = enter_load_fire | enter_reuse_fire | stream_load_fire | stream_reuse_fire;

assign load_fire  = enter_load_fire | stream_load_fire;
assign reuse_fire = enter_reuse_fire | stream_reuse_fire;
assign reuse_stream_done = reuse_fire & rowbuf_valid &
                           (rowbuf_rd_addr == (rowbuf_block_count - 1'b1));

assign rowbuf_write_fire = enter_load_fire | stream_load_fire;
assign rowbuf_read_fire  = (enter_reuse_fire | stream_reuse_fire) & rowbuf_valid;

assign selected_weight_dout = (weight_bank_sel_d1 == 1'b0) ? weight_dout_bank1 : weight_dout_bank0;

wire array_valid_out_unused;
mxfp8_array_fp32 #(
    .LANES(LLMT_NUM)
) u_array_fp32 (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(issue_valid),
    .last_in(issue_last),
    .data_in(issue_data),
    .scale_data_in(issue_scale_data),
    .weight_in(issue_weight),
    .scale_weight_in(issue_scale_weight),
    .data_out(llmt_data_out_bus),
    .lane_valid_out(llmt_valid_out),
    .valid_out(array_valid_out_unused)
);

genvar i;
generate
    for (i = 0; i < LLMT_NUM; i = i + 1) begin : llmt_array
        mxfp8_mxe_sram #(
            .DATA_W(DATA_W+SCALE_W),
            .ADDR_W(1)
        ) u_weight_sram_bank0 (
            .clk(clk),
            .csb(weight_csb_bank0[i]),
            .web(weight_web_bank0[i]),
            .addr(1'b0),
            .din({scale_weight_in[i*SCALE_W +: SCALE_W],
                  weight_in[i*DATA_W +: DATA_W]}),
            .dout(weight_dout_bank0[i*(SCALE_W + DATA_W) +: (SCALE_W + DATA_W)])
        );

        mxfp8_mxe_sram #(
            .DATA_W(DATA_W+SCALE_W),
            .ADDR_W(1)
        ) u_weight_sram_bank1 (
            .clk(clk),
            .csb(weight_csb_bank1[i]),
            .web(weight_web_bank1[i]),
            .addr(1'b0),
            .din({scale_weight_in[i*SCALE_W +: SCALE_W],
                  weight_in[i*DATA_W +: DATA_W]}),
            .dout(weight_dout_bank1[i*(SCALE_W + DATA_W) +: (SCALE_W + DATA_W)])
        );
    end
endgenerate

// 乒乓buffer切换权重bank的信号延迟一个周期，保证llmt在同一个cycle内使用同一组权重
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        stream_fire_d1     <= 1'b0;
        weight_bank_sel_d1 <= 1'b0;
    end else begin
        stream_fire_d1     <= stream_fire;
        weight_bank_sel_d1 <= weight_bank_sel;
    end
end

// load状态下，数据直接来自输入端，时序对齐处理
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        data_pipe_d1       <= {DATA_W{1'b0}};
        scale_data_pipe_d1 <= 8'd0;
        last_pipe_d1       <= 1'b0;
        weight_pipe_d1     <= {(LLMT_NUM*DATA_W){1'b0}};
        scale_weight_pipe_d1 <= {(LLMT_NUM*SCALE_W){1'b0}};
    end else if (rowbuf_write_fire) begin
        data_pipe_d1       <= data_in;
        scale_data_pipe_d1 <= scale_data_in;
        last_pipe_d1       <= last_in;
        weight_pipe_d1     <= weight_in;
        scale_weight_pipe_d1 <= scale_weight_in;
    end else if (rowbuf_read_fire) begin
        weight_pipe_d1     <= weight_in;
        scale_weight_pipe_d1 <= scale_weight_in;
    end
end

// reuse状态下，数据直接来自行buffer，时序对齐处理
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        load_fire_d1        <= 1'b0;
        reuse_fire_d1       <= 1'b0;
        rowbuf_last_d1      <= 1'b0;
    end else begin
        load_fire_d1        <= load_fire;
        reuse_fire_d1       <= reuse_fire;
        rowbuf_last_d1      <= rowbuf_read_fire &&
                               (rowbuf_rd_addr == rowbuf_block_count - 1'b1);
    end
end

integer k;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        issue_valid_r      <= 1'b0;
        issue_last_r       <= 1'b0;
        issue_data_r       <= {DATA_W{1'b0}};
        issue_scale_data_r <= {SCALE_W{1'b0}};
        issue_weight_r     <= {(LLMT_NUM*DATA_W){1'b0}};
        issue_scale_weight_r <= {(LLMT_NUM*SCALE_W){1'b0}};
    end else begin
        issue_valid_r <= 1'b0;

        if (stream_fire_d1) begin
            issue_weight_r       <= weight_pipe_d1;
            issue_scale_weight_r <= scale_weight_pipe_d1;

            if (load_fire_d1) begin
                issue_data_r       <= data_pipe_d1;
                issue_scale_data_r <= scale_data_pipe_d1;
                issue_last_r       <= last_pipe_d1;
            end else if (reuse_fire_d1) begin
                issue_data_r       <= rowbuf_dout[DATA_W-1:0];
                issue_scale_data_r <= rowbuf_dout[ROWBUF_W-1:DATA_W];
                issue_last_r       <= rowbuf_last_d1;
            end

            issue_valid_r <= 1'b1;
        end
    end
end

always @(*) begin
    rowbuf_csb  = 1'b1;
    rowbuf_web  = 1'b1;
    rowbuf_addr = rowbuf_wr_addr;
    rowbuf_din  = {ROWBUF_W{1'b0}};

    if (rowbuf_write_fire) begin
        rowbuf_csb  = 1'b0;
        rowbuf_web  = 1'b0;
        rowbuf_addr = rowbuf_wr_addr;
        rowbuf_din  = {scale_data_in, data_in};
    end else if (rowbuf_read_fire) begin
        rowbuf_csb  = 1'b0;
        rowbuf_web  = 1'b1;
        rowbuf_addr = rowbuf_rd_addr;
    end
end
// load状态下，写输入数据缓存地址控制
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rowbuf_wr_addr     <= {ROWBUF_ADDR_W{1'b0}};
        rowbuf_block_count <= {ROWBUF_ADDR_W{1'b0}};
        rowbuf_valid       <= 1'b0;
    end else if (enter_load_fire) begin
        rowbuf_valid       <= 1'b0;
        if (last_in) begin
            rowbuf_block_count <= {{(ROWBUF_ADDR_W-1){1'b0}}, 1'b1};
            rowbuf_wr_addr     <= {ROWBUF_ADDR_W{1'b0}};
            rowbuf_valid       <= 1'b1;
        end else begin
            rowbuf_wr_addr     <= {{(ROWBUF_ADDR_W-1){1'b0}}, 1'b1};
            rowbuf_block_count <= {ROWBUF_ADDR_W{1'b0}};
        end
    end else if (rowbuf_write_fire) begin
        if (last_in) begin
            rowbuf_block_count <= rowbuf_wr_addr + 1'b1;
            rowbuf_wr_addr     <= {ROWBUF_ADDR_W{1'b0}};
            rowbuf_valid       <= 1'b1;
        end else begin
            rowbuf_wr_addr <= rowbuf_wr_addr + 1'b1;
        end
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rowbuf_rd_addr <= {ROWBUF_ADDR_W{1'b0}};
    end else if (current_state == S_SWITCH_TILE) begin
        if (rowbuf_read_fire) begin
            if (rowbuf_rd_addr == (rowbuf_block_count - 1'b1))
                rowbuf_rd_addr <= {ROWBUF_ADDR_W{1'b0}};
            else
                rowbuf_rd_addr <= rowbuf_rd_addr + 1'b1;
        end else begin
            rowbuf_rd_addr <= {ROWBUF_ADDR_W{1'b0}};
        end
    end else if (reuse_fire && rowbuf_valid) begin
        if (rowbuf_rd_addr == (rowbuf_block_count - 1'b1))
            rowbuf_rd_addr <= {ROWBUF_ADDR_W{1'b0}};
        else
            rowbuf_rd_addr <= rowbuf_rd_addr + 1'b1;
    end
end


mxfp8_mxe_sram #(
    .DATA_W(ROWBUF_W),
    .ADDR_W(ROWBUF_ADDR_W)
) u_rowbuf_sram (
    .clk(clk),
    .csb(rowbuf_csb),
    .web(rowbuf_web),
    .addr(rowbuf_addr),
    .din(rowbuf_din),
    .dout(rowbuf_dout)
);

//每个cycle发出一个block的计算任务，并在发射一个block后切换权重bank
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        weight_bank_sel <= 1'b0;
    end else if (stream_fire) begin
        weight_bank_sel <= ~weight_bank_sel;
    end
end

always @(*) begin
    weight_csb_bank0 = {LLMT_NUM{1'b1}};
    weight_web_bank0 = {LLMT_NUM{1'b1}};
    weight_csb_bank1 = {LLMT_NUM{1'b1}};
    weight_web_bank1 = {LLMT_NUM{1'b1}};

    if (stream_fire) begin
        if (weight_bank_sel == 1'b0) begin
            // bank0 write, bank1 read
            weight_csb_bank0 = {LLMT_NUM{1'b0}};
            weight_web_bank0 = {LLMT_NUM{1'b0}};
            weight_csb_bank1 = {LLMT_NUM{1'b0}};
            weight_web_bank1 = {LLMT_NUM{1'b1}};
        end else begin
            // bank1 write, bank0 read
            weight_csb_bank0 = {LLMT_NUM{1'b0}};
            weight_web_bank0 = {LLMT_NUM{1'b1}};
            weight_csb_bank1 = {LLMT_NUM{1'b0}};
            weight_web_bank1 = {LLMT_NUM{1'b0}};
        end
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        current_state <= S_IDLE;
    end else begin
        current_state <= next_state;
    end
end

always @(*) begin
    case (current_state)
        S_IDLE: begin
            if (valid_in) begin
                next_state = S_STREAM_LOAD;
            end else begin
                next_state = S_IDLE;
            end
        end
        S_STREAM_LOAD: begin
            if (load_fire && last_in) begin
                next_state = S_SWITCH_TILE;
            end else begin
                next_state = S_STREAM_LOAD;
            end
        end
        S_STREAM_REUSE: begin
            if (reuse_stream_done) begin
                next_state = S_SWITCH_TILE;
            end else begin
                next_state = S_STREAM_REUSE;
            end
        end
        S_SWITCH_TILE: begin
            if(mxe_calc_done) begin
                next_state = S_IDLE;
            end else if (valid_in) begin
                next_state = row_reuse_en ? S_STREAM_REUSE : S_STREAM_LOAD;
            end else begin
                next_state = S_SWITCH_TILE;
            end
        end
        default: next_state = S_IDLE;
    endcase
end

always @(*) begin
    valid_out = &llmt_valid_out;
end

endmodule

module mxfp8_mxe_sram #(
    parameter DATA_W = 32,
    parameter ADDR_W = 1
) (
    input                   clk,
    input                   csb,
    input                   web,
    input  [ADDR_W-1:0]     addr,
    input  [DATA_W-1:0]     din,
    output reg [DATA_W-1:0] dout
);

reg [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

always @(posedge clk) begin
    if (!csb) begin
        if (!web) begin
            mem[addr] <= din;
        end
        dout <= mem[addr];
    end
end

endmodule
