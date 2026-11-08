// Write-interface boundary for the online GENERIC write pipeline.
module dma_w_itf (
    input  wire         pipe_active,
    input  wire [31:0]  pipe_addr,
    input  wire         pipe_last,
    input  wire [1:0]   pipe_priority,
    output wire         pipe_beat_fire,
    input  wire         gen_wr_valid,
    output wire         gen_wr_ready,
    input  wire [255:0] gen_wr_data,
    input  wire [31:0]  gen_wr_strb,
    output wire         mem_req_valid,
    input  wire         mem_req_ready,
    output wire [31:0]  mem_req_addr,
    output wire [255:0] mem_req_data,
    output wire [31:0]  mem_req_strb,
    output wire         mem_req_last,
    output wire [1:0]   mem_req_priority
);
    assign mem_req_valid = pipe_active && gen_wr_valid;
    assign mem_req_addr = pipe_addr;
    assign mem_req_data = gen_wr_data;
    assign mem_req_strb = gen_wr_strb;
    assign mem_req_last = pipe_last;
    assign mem_req_priority = pipe_priority;
    assign gen_wr_ready = pipe_active && mem_req_ready;
    assign pipe_beat_fire = gen_wr_valid && gen_wr_ready;
endmodule
