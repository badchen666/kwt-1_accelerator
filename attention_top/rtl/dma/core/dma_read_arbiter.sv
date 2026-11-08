// Five-client, single-grant 32-byte read arbiter.
// Client 0: descriptor; 1: generic; 2: weight; 3: activation; 4: quantizer.
module dma_read_arbiter (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [4:0]   req_valid,
    output reg  [4:0]   req_ready,
    input  wire [159:0] req_addr,
    input  wire [39:0]  req_tag,
    input  wire [4:0]   req_last,
    input  wire [9:0]   req_priority,
    input  wire [4:0]   req_credit,
    output reg          mem_req_valid,
    input  wire         mem_req_ready,
    output reg  [31:0]  mem_req_addr,
    output reg  [7:0]   mem_req_tag,
    output reg          mem_req_last,
    output reg  [4:0]   grant_onehot
);
    reg [5:0] high_burst_count;
    reg [2:0] selected;
    reg       selected_valid;
    reg [1:0] best_priority;
    reg       hold_valid;
    reg [2:0] hold_client;

    always @* begin
        selected        = 3'd0;
        selected_valid  = 1'b0;
        best_priority   = 2'd0;

        if (hold_valid) begin
            selected       = hold_client;
            selected_valid = 1'b1;
        end else if (req_valid[0] && req_credit[0]) begin
            selected       = 3'd0;
            selected_valid = 1'b1;
        end else begin
            // Generic is the initial non-quantizer candidate.
            if (req_valid[1] && req_credit[1]) begin
                selected       = 3'd1;
                selected_valid = 1'b1;
                best_priority  = req_priority[3:2];
            end
            // Activation replaces Generic only with strictly higher priority.
            if (req_valid[3] && req_credit[3] &&
                (!selected_valid || req_priority[7:6] > best_priority)) begin
                selected       = 3'd3;
                selected_valid = 1'b1;
                best_priority  = req_priority[7:6];
            end
            // Weight wins equal-priority ties against both Generic and Activation.
            if (req_valid[2] && req_credit[2] &&
                (!selected_valid || req_priority[5:4] >= best_priority)) begin
                selected       = 3'd2;
                selected_valid = 1'b1;
                best_priority  = req_priority[5:4];
            end

            // Quantizer is granted alone or after a bounded high-priority burst.
            if (req_valid[4] && req_credit[4] &&
                (!selected_valid || high_burst_count >= 6'd32)) begin
                selected       = 3'd4;
                selected_valid = 1'b1;
            end
        end

        mem_req_valid = selected_valid;
        mem_req_addr  = 32'd0;
        mem_req_tag   = 8'd0;
        mem_req_last  = 1'b0;
        req_ready     = 5'd0;
        grant_onehot  = 5'd0;
        if (selected_valid) begin
            mem_req_addr = req_addr[selected*32 +: 32];
            mem_req_tag  = {req_tag[selected*8 + 4 +: 4],
                            req_last[selected], selected};
            mem_req_last = req_last[selected];
            req_ready[selected] = mem_req_ready;
            grant_onehot[selected] = mem_req_ready;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            high_burst_count <= 6'd0;
            hold_valid <= 1'b0;
            hold_client <= 3'd0;
        end else begin
            if (hold_valid) begin
                if (mem_req_ready)
                    hold_valid <= 1'b0;
            end else if (mem_req_valid && !mem_req_ready) begin
                hold_valid <= 1'b1;
                hold_client <= selected;
            end

            if (mem_req_valid && mem_req_ready) begin
                if (selected == 3'd4)
                    high_burst_count <= 6'd0;
                else if (selected != 3'd0 && high_burst_count < 6'd32)
                    high_burst_count <= high_burst_count + 1'b1;
            end
        end
    end
endmodule
