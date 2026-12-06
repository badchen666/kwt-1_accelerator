`timescale 1ns/1ps
// Five registered arithmetic stages. Global elastic stall preserves all tags.
module fp32_add_pipe(
    input wire clk,rst_n,s_valid,output wire s_ready,
    input wire [31:0] s_a,s_b,s_tag,input wire s_last,
    output wire m_valid,input wire m_ready,output reg [31:0] m_data,
    output wire [31:0] m_tag,output wire m_last,output reg [1:0] m_error
);
    reg [4:0] valid;
    reg [31:0] tags[0:4]; reg [4:0] lasts;
    reg [31:0] a,b;
    reg [26:0] mantissa_a,mantissa_b;
    reg [27:0] sum,normalized;
    reg [8:0] exp1,exp2,exp3;
    reg sign1,sign2,sign3,same_sign,invalid1,invalid2,invalid3;
    wire advance=!valid[4] || m_ready;
    assign s_ready=advance;
    assign m_valid=valid[4]; assign m_tag=tags[4]; assign m_last=lasts[4];
    wire swap=a[30:0]<b[30:0];
    wire [31:0] larger_operand=swap ? b : a;
    wire [31:0] smaller_operand=swap ? a : b;
    wire [7:0] large_exponent=larger_operand[30:23]==0 ? 8'd1 : larger_operand[30:23];
    wire [7:0] small_exponent=smaller_operand[30:23]==0 ? 8'd1 : smaller_operand[30:23];
    wire [8:0] difference={1'b0,large_exponent}-{1'b0,small_exponent};
    wire [26:0] large_significand={larger_operand[30:23]!=0,larger_operand[22:0],3'b000};
    wire [26:0] small_significand={smaller_operand[30:23]!=0,smaller_operand[22:0],3'b000};
    function automatic [26:0] jam(input [26:0] value,input [8:0] shift);
        reg [26:0] mask;
        begin
            if(shift==0)jam=value;
            else if(shift>=27)jam={26'd0,(|value)};
            else begin mask=(27'd1<<shift)-1'b1;jam=(value>>shift)|{26'd0,(|(value&mask))};end
        end
    endfunction
    function automatic [4:0] left_amount(input [27:0] value,input [8:0] exp);
        integer i,msb,amount;
        begin
            msb=0;for(i=0;i<27;i=i+1)if(value[i])msb=i;
            amount=26-msb;if(amount>exp-1)amount=exp-1;
            left_amount=amount[4:0];
        end
    endfunction

    wire [27:0] carried=sum[27] ? (sum>>1)|{27'd0,sum[0]} : sum;
    wire [8:0] carry_exponent=exp2+sum[27];
    wire [4:0] left_shift=left_amount(carried,carry_exponent);
    wire round_up=normalized[2:0]>4 || (normalized[2:0]==4 && normalized[3]);
    wire [24:0] rounded=normalized[27:3]+round_up;
    wire [23:0] final_significand=rounded[24] ? rounded[24:1] : rounded[23:0];
    wire [8:0] final_exponent=exp3+rounded[24];
    wire [7:0] encoded_exponent=final_exponent==1 && !final_significand[23] ? 8'd0 : final_exponent[7:0];
    wire payload_advance = s_valid || (|valid);
    integer i;
    always @(posedge clk) begin
        if(!rst_n) begin valid<=0; lasts<=0; end
        else if(advance) begin
            valid<={valid[3:0],s_valid}; lasts<={lasts[3:0],s_last};
            if (payload_advance) begin
                tags[0]<=s_tag; for(i=1;i<5;i=i+1)tags[i]<=tags[i-1];
                a<=s_a; b<=s_b;
                mantissa_a<=large_significand; mantissa_b<=jam(small_significand,difference);
                exp1<={1'b0,large_exponent}; sign1<=larger_operand[31];
                same_sign<=larger_operand[31]==smaller_operand[31];
                invalid1<=a[30:23]==255 || b[30:23]==255;
                sum<=same_sign ? {1'b0,mantissa_a}+{1'b0,mantissa_b} : {1'b0,mantissa_a}-{1'b0,mantissa_b};
                exp2<=exp1; sign2<=sign1; invalid2<=invalid1;
                normalized<=carried<<left_shift; exp3<=carry_exponent-left_shift;
                sign3<=sign2; invalid3<=invalid2;
                m_error<=invalid3 ? 2'd1 : final_exponent>=255 ? 2'd2 : 2'd0;
                m_data<=invalid3 || final_exponent>=255 || final_significand==0 ? 32'd0 : {sign3,encoded_exponent,final_significand[22:0]};
            end
        end
    end
endmodule
