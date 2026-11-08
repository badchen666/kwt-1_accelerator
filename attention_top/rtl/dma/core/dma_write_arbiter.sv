// Four-client, single-grant 32-byte write arbiter.
// Client 0: generic; 1: quantizer data; 2: quantizer scale; 3: auxiliary.
module dma_write_arbiter (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [3:0]   req_valid,
    output reg  [3:0]   req_ready,
    input  wire [127:0] req_addr,
    input  wire [1023:0] req_data,
    input  wire [127:0] req_strb,
    input  wire [3:0]   req_last,
    input  wire [7:0]   req_priority,
    output reg          mem_req_valid,
    input  wire         mem_req_ready,
    output reg  [31:0]  mem_req_addr,
    output reg  [255:0] mem_req_data,
    output reg  [31:0]  mem_req_strb,
    output reg          mem_req_last,
    output reg  [3:0]   grant_onehot
);
    reg [1:0] selected;
    reg       selected_valid;
    reg [1:0] best_priority;
    reg       hold_valid;
    reg [1:0] hold_client;
    integer   i;

    always @* begin
        selected       = 2'd0;
        selected_valid = 1'b0;
        best_priority  = 2'd0;
        if (hold_valid) begin
            selected       = hold_client;
            selected_valid = 1'b1;
        end else begin
            for (i = 0; i < 4; i = i + 1) begin
                if (req_valid[i] &&
                    (!selected_valid || req_priority[i*2 +: 2] > best_priority)) begin
                    selected       = i[1:0];
                    selected_valid = 1'b1;
                    best_priority  = req_priority[i*2 +: 2];
                end
            end
        end

        mem_req_valid = selected_valid;
        mem_req_addr  = 32'd0;
        mem_req_data  = 256'd0;
        mem_req_strb  = 32'd0;
        mem_req_last  = 1'b0;
        req_ready     = 4'd0;
        grant_onehot  = 4'd0;
        if (selected_valid) begin
            mem_req_addr = req_addr[selected*32 +: 32];
            mem_req_data = req_data[selected*256 +: 256];
            mem_req_strb = req_strb[selected*32 +: 32];
            mem_req_last = req_last[selected];
            req_ready[selected] = mem_req_ready;
            grant_onehot[selected] = mem_req_ready;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hold_valid <= 1'b0;
            hold_client <= 2'd0;
        end else if (hold_valid) begin
            if (mem_req_ready)
                hold_valid <= 1'b0;
        end else if (mem_req_valid && !mem_req_ready) begin
            hold_valid <= 1'b1;
            hold_client <= selected;
        end
    end
endmodule
