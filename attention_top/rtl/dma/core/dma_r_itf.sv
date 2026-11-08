// Read-interface boundary for descriptor and generic-online pipelines.
module dma_r_itf (
    input  wire         parser_req_valid,
    output wire         parser_req_ready,
    input  wire [31:0]  parser_req_addr,
    output wire         parser_resp_valid,
    input  wire         pipe_req_valid,
    output wire         pipe_req_ready,
    input  wire [31:0]  pipe_req_addr,
    input  wire         pipe_req_last,
    input  wire [1:0]   pipe_req_priority,
    input  wire         pipe_req_credit,
    output wire         pipe_resp_valid,
    input  wire         pipe_resp_last,

    output wire         desc_req_valid,
    input  wire         desc_req_ready,
    output wire [31:0]  desc_req_addr,
    input  wire         desc_resp_valid,
    output wire         gen_req_valid,
    input  wire         gen_req_ready,
    output wire [31:0]  gen_req_addr,
    output wire         gen_req_last,
    output wire [1:0]   gen_req_priority,
    output wire         gen_req_credit,
    input  wire         gen_resp_valid,
    output wire         gen_resp_last
);
    assign desc_req_valid = parser_req_valid;
    assign parser_req_ready = desc_req_ready;
    assign desc_req_addr = parser_req_addr;
    assign parser_resp_valid = desc_resp_valid;

    assign gen_req_valid = pipe_req_valid;
    assign pipe_req_ready = gen_req_ready;
    assign gen_req_addr = pipe_req_addr;
    assign gen_req_last = pipe_req_last;
    assign gen_req_priority = pipe_req_priority;
    assign gen_req_credit = pipe_req_credit;
    assign pipe_resp_valid = gen_resp_valid;
    assign gen_resp_last = pipe_resp_last;
endmodule
