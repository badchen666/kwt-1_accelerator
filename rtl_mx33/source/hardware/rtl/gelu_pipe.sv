`timescale 1ns/1ps
// Four registered stages; the frozen table is a replicated combinational ROM
// with two independent reads (index and index+1), not a single-port SRAM.
module gelu_pipe(
    input wire clk,rst_n,s_valid,output wire s_ready,
    input wire [31:0] s_data,s_tag,input wire s_last,
    output wire m_valid,input wire m_ready,output reg [31:0] m_data,
    output wire [31:0] m_tag,output wire m_last,m_error
);
    reg [3:0] valid,lasts,errors;
    reg [31:0] tags[0:3],raw,raw1,raw2;
    reg [1:0] bypass,bypass2;
    reg signed [20:0] x; reg signed [24:0] y;
    `include "gelu_rom.svh"
    `include "gelu_delta_rom.svh"
    function automatic signed [20:0] q16(input [31:0] value);
        reg [23:0] mantissa;
        reg [24:0] quotient,remainder,half,mask;
        integer shift;
        begin
            mantissa={1'b1,value[22:0]};shift=134-value[30:23];
            if(value[30:23]==0 || shift>=25)q16=0;
            else begin
                quotient={1'b0,mantissa}>>shift;
                mask=(25'd1<<shift)-1'b1;
                remainder={1'b0,mantissa}&mask;half=25'd1<<(shift-1);
                if(remainder>half || (remainder==half && quotient[0]))quotient=quotient+1'b1;
                q16=value[31] ? -$signed(quotient[20:0]) : $signed(quotient[20:0]);
            end
        end
    endfunction
    function automatic signed [24:0] rounded(input signed [37:0] value);
        reg [37:0] magnitude,quotient;
        begin
            magnitude=value<0 ? -value : value;quotient=magnitude>>11;
            if(magnitude[10:0]>1024 || (magnitude[10:0]==1024 && quotient[0]))quotient=quotient+1'b1;
            rounded=value<0 ? -$signed(quotient[24:0]) : $signed(quotient[24:0]);
        end
    endfunction
    function automatic [31:0] pack_fp32(input signed [24:0] value);
        reg [24:0] magnitude;
        reg [23:0] normalized;
        reg [7:0] exponent;
        integer index,msb;
        begin
            magnitude=value<0 ? -value : value;msb=0;
            for(index=0;index<24;index=index+1)if(magnitude[index])msb=index;
            normalized=magnitude[23:0]<<(23-msb);exponent=msb+107;
            pack_fp32=magnitude==0 ? 32'd0 : {value[24],exponent,normalized[22:0]};
        end
    endfunction
    wire [20:0] offset=x+21'sd524288;
    wire [8:0] index=offset[19:11];
    wire [10:0] fraction=offset[10:0];
    wire signed [16:0] delta=gelu_delta_table[index];
    wire signed [37:0] product=delta*$signed({1'b0,fraction});

    wire advance=!valid[3] || m_ready;
    assign s_ready=advance; assign m_valid=valid[3];
    assign m_tag=tags[3]; assign m_last=lasts[3]; assign m_error=errors[3];
    wire payload_advance = s_valid || (|valid);
    integer i;
    always @(posedge clk) begin
        if(!rst_n)begin valid<=0; lasts<=0; errors<=0; end
        else if(advance)begin
            valid<={valid[2:0],s_valid}; lasts<={lasts[2:0],s_last};
            errors<={errors[2:0],s_data[30:23]==255};
            if (payload_advance) begin
                tags[0]<=s_tag; for(i=1;i<4;i=i+1)tags[i]<=tags[i-1];
                raw<=s_data; raw1<=raw; raw2<=raw1;
                if(raw[30:23]==255)begin bypass<=3; x<=0; end
                else if(raw[30:0]>=31'h41000000)begin bypass<=raw[31] ? 2 : 1; x<=0; end
                else begin bypass<=0; x<=q16(raw); end
                bypass2<=bypass;
                if(bypass!=0)y<=0;
                else if(x>=21'sd524288)y<=gelu_table[512];
                else y<=gelu_table[index]+rounded(product);
                m_data<=bypass2==1 ? raw2 : bypass2==0 ? pack_fp32(y) : 32'd0;
            end
        end
    end
endmodule
