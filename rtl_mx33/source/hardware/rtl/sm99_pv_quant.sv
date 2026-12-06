`timescale 1ns/1ps
module sm99_pv_byte(input wire [16:0] probability, input wire [7:0] scale, output reg [7:0] code);
    reg [34:0] normalized;
    reg [34:0] quotient,remainder,half;
    integer i,leading,shift,exponent,rounded;
    always @* begin
        normalized=0;quotient=0;remainder=0;half=0;leading=0;shift=0;exponent=0;rounded=0;code=8'h80;
        if(probability!=0 && scale>=103 && scale<=119)begin
            normalized={18'b0,probability} << (120-scale);
            for(i=0;i<35;i=i+1)if(normalized[i])leading=i;
            if(leading<3)code=normalized[7:0];
            else begin
                shift=leading-3;quotient=normalized >> shift;
                if(shift!=0)begin
                    remainder=normalized & ((35'd1 << shift)-1'b1);half=35'd1 << (shift-1);
                    rounded=quotient+((remainder>half)||((remainder==half)&&quotient[0]));
                end else rounded=quotient;
                exponent=leading-2;
                if(rounded==16)begin rounded=8;exponent=exponent+1;end
                code=exponent*8+rounded-8;
            end
        end
    end
endmodule

// Collect 99 probabilities, then stream four 32-element blocks, including pad zeros.
module sm99_pv_quant(
    input wire clk,rst_n,cmd_valid,output wire cmd_ready,input wire [31:0] cmd_tag,
    input wire s_valid,output wire s_ready,input wire [16:0] s_data,input wire s_last,
    output wire m_valid,input wire m_ready,output wire [7:0] m_data,m_scale,
    output wire m_last,output wire [31:0] m_tag,
    output wire status_valid,input wire status_ready,output wire [31:0] status_tag,
    output wire [2:0] status_code
);
    localparam IDLE=0,LOAD=1,OUTPUT=2,STATUS=3;
    reg [1:0] state;
    reg [6:0] index;
    reg [31:0] tag;
    reg [2:0] result;
    reg [16:0] row [0:98];
    reg [16:0] maxima [0:3];
    reg [7:0] scale;
    reg found;
    integer j;
    wire [16:0] probability=index<99?row[index]:17'd0;
    always @* begin
        scale=127;found=0;
        for(j=0;j<17;j=j+1)begin
            if(!found && maxima[index[6:5]]!=0 && {maxima[index[6:5]],8'b0}<=(32'd448 << j))begin
                scale=103+j;found=1;
            end
        end
    end
    sm99_pv_byte quantize(probability,scale,m_data);
    assign cmd_ready=state==IDLE;
    assign s_ready=state==LOAD;
    assign m_valid=state==OUTPUT;
    assign m_scale=scale;
    assign m_tag=tag;
    assign m_last=index==127;
    assign status_valid=state==STATUS;
    assign status_tag=tag;
    assign status_code=result;
    always @(posedge clk)begin
        if(!rst_n)begin
            state<=IDLE;index<=0;tag<=0;result<=0;
            maxima[0]<=0;maxima[1]<=0;maxima[2]<=0;maxima[3]<=0;
        end else case(state)
            IDLE:if(cmd_valid)begin
                state<=LOAD;index<=0;tag<=cmd_tag;result<=0;
                maxima[0]<=0;maxima[1]<=0;maxima[2]<=0;maxima[3]<=0;
            end
            LOAD:if(s_valid)begin
                if(s_last!=(index==98))begin result<=1;state<=STATUS;end
                else if(s_data>65536)begin result<=2;state<=STATUS;end
                else begin
                    row[index]<=s_data;
                    if(s_data>maxima[index[6:5]])maxima[index[6:5]]<=s_data;
                    if(index==98)begin index<=0;state<=OUTPUT;end
                    else index<=index+1'b1;
                end
            end
            OUTPUT:if(m_ready)begin
                if(index==127)state<=STATUS;
                else index<=index+1'b1;
            end
            STATUS:if(status_ready)state<=IDLE;
        endcase
    end
endmodule
