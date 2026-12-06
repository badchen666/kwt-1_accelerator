`timescale 1ns/1ps
`ifdef KWT_P0
`include "kwt_probability_register_bank.svh"
`endif
// Exact SM99 multi-row pipeline. Two synchronous input banks, two synchronous
// exponent banks, two 32x17 probability banks and four ordered descriptors.
// Payload SRAMs use one synchronous port per bank. P bytes are prefetched
// through an elastic output slot; descriptor/control registers remain standard cells.
module attention_softmax_pipe_sram(
    input wire clk,rst_n,cmd_valid,output wire cmd_ready,input wire [31:0] cmd_tag,
    input wire s_valid,output wire s_ready,input wire [31:0] s_qk,input wire s_last,
    output wire m_valid,input wire m_ready,output wire [7:0] m_data,m_scale,
    output wire m_last,output wire [31:0] m_tag,
    output wire status_valid,input wire status_ready,output wire [31:0] status_tag,
    output wire [2:0] status_code,output wire [1:0] status_source
);
    localparam FREE=0,LOAD=1,EXP_READY=2,EXP=3,RECIP_READY=4,RECIP=5,
               NORM_READY=6,NORM=7,DRAIN=8,COMPLETE=9;
    reg [3:0] state[0:3]; reg [31:0] tags[0:3];
    reg [2:0] errors[0:3]; reg [1:0] sources[0:3];
    reg signed [23:0] maxima[0:3];
    reg [30:0] denominators[0:3],reciprocals[0:3];
    reg input_bank[0:3],exponent_bank[0:3];
    reg [3:0] context_has_exp;
    reg [1:0] input_used,exponent_used;
    reg input_allocate,exponent_allocate;
    reg [1:0] allocate,retire,exp_pointer,recip_pointer,norm_pointer;
    reg loading; reg [1:0] load_context; reg [6:0] load_index;
    // Four byte blocks require at least 128 output clocks per admitted row.
    // Pace admission to that physical port rather than fill descriptors in an
    // initial 99-clock burst and expose a large one-off credit-recovery gap.
    reg [6:0] admission_wait;
    wire signed [23:0] input_code; wire [1:0] input_error;
    sm99_qk_fp32 input_conversion(s_qk,input_code,input_error);
    assign cmd_ready=!loading && admission_wait==0 && state[allocate]==FREE && !input_used[input_allocate];
    assign s_ready=loading;
    assign status_valid=state[retire]==COMPLETE;
    assign status_tag=tags[retire]; assign status_code=errors[retire]; assign status_source=sources[retire];

    reg exp_active,exp_read_valid,exp_ibank,exp_ebank;
    reg [1:0] exp_context; reg [6:0] exp_issue,exp_read_index;
    wire signed [23:0] exp_read_data; reg [30:0] exp_sum;
    wire signed [24:0] difference=$signed({exp_read_data[23],exp_read_data})-
        $signed({maxima[exp_context][23],maxima[exp_context]});
    wire [24:0] exp_value;
    sm99_exp exponential(difference,exp_value);

    reg [1:0] recip_phase,recip_context;
    reg [30:0] denominator,reciprocal_remainder;
    reg [54:0] dividend,quotient; reg [5:0] div_count;
    wire [31:0] trial={reciprocal_remainder,dividend[54]};
    wire subtract=trial>={1'b0,denominator};
    wire [31:0] next_remainder=subtract ? trial-{1'b0,denominator} : trial;
    wire reciprocal_up=({reciprocal_remainder,1'b0}>{1'b0,denominator}) ||
        (({reciprocal_remainder,1'b0}=={1'b0,denominator}) && quotient[0]);

    reg norm_active,norm_read_valid,norm_ebank;
    reg [1:0] norm_context; reg [6:0] norm_issue,norm_read_index;
    wire [24:0] norm_read_data;
    wire [55:0] norm_product=norm_read_data*reciprocals[norm_context];
    wire [18:0] probability={1'b0,norm_product[55:38]}+
        ((norm_product[37:0]>38'd137438953472) ||
         ((norm_product[37:0]==38'd137438953472) && norm_product[38]));

    reg [1:0] p_ready;
    reg p_allocate,p_retire; reg [4:0] p_input_index,p_output_index;
    reg [16:0] p_maximum;
    reg [5:0] p_issue_index; reg p_output_valid;
    reg [7:0] p_scale[0:1]; reg [1:0] p_context[0:1]; reg [1:0] p_last;
    reg [5:0] p_length[0:1];
    wire norm_accept=norm_read_valid && !p_ready[p_allocate];
    wire norm_issue_read=norm_active && norm_issue<99 && (!norm_read_valid || norm_accept);
    wire [16:0] next_p_max=probability[16:0]>p_maximum ? probability[16:0] : p_maximum;
    function automatic [7:0] probability_scale(input [16:0] maximum);
        integer j; reg found;
        begin
            probability_scale=127; found=0;
            for(j=0;j<17;j=j+1)
                if(!found && maximum!=0 && {maximum,8'b0}<=(32'd448<<j))begin
                    probability_scale=103+j; found=1;
                end
        end
    endfunction
    wire row_write=rst_n && s_valid && s_ready && s_last==(load_index==98) && input_error==0;
    wire exp_read_enable=rst_n && exp_active && exp_issue<99;
    wire p_output_advance=!p_output_valid || m_ready;
    wire p_read_issue=rst_n && p_ready[p_retire] && p_issue_index<32 && p_output_advance;
    wire p_payload_read=p_read_issue && p_issue_index<p_length[p_retire];
    wire signed [23:0] row_q[0:1]; wire [24:0] exponent_q[0:1]; wire [16:0] probability_q[0:1];
    genvar bank;
    generate for(bank=0;bank<2;bank=bank+1)begin: payload_banks
        pipeline_sram_1r1w #(.WIDTH(24),.DEPTH(99),.DUAL_PORT(0)) input_cache(
            .clk(clk),.read_en(exp_read_enable && exp_ibank==bank),.read_address(exp_issue),.read_data(row_q[bank]),
            .write_en(row_write && input_bank[load_context]==bank),.write_address(load_index),
            .write_data(input_code),.write_mask(24'hffffff));
        pipeline_sram_1r1w #(.WIDTH(25),.DEPTH(99),.DUAL_PORT(0)) exponent_cache(
            .clk(clk),.read_en(rst_n && norm_issue_read && norm_ebank==bank),.read_address(norm_issue),.read_data(exponent_q[bank]),
            .write_en(rst_n && exp_read_valid && exp_ebank==bank),.write_address(exp_read_index),
            .write_data(exp_value),.write_mask(25'h1ffffff));
`ifdef KWT_P0
        kwt_probability_register_bank probability_cache(
`else
        pipeline_sram_1r1w #(.WIDTH(17),.DEPTH(32),.DUAL_PORT(0)) probability_cache(
`endif
            .clk(clk),.read_en(p_payload_read && p_retire==bank),.read_address(p_issue_index[4:0]),.read_data(probability_q[bank]),
            .write_en(rst_n && norm_accept && p_allocate==bank),.write_address(p_input_index),
            .write_data(probability[16:0]),.write_mask(17'h1ffff));
    end endgenerate
    assign exp_read_data=row_q[exp_ibank];
    assign norm_read_data=exponent_q[norm_ebank];
    wire [16:0] output_probability=p_output_index<p_length[p_retire] ? probability_q[p_retire] : 17'd0;
    sm99_pv_byte output_conversion(output_probability,p_scale[p_retire],m_data);
    assign m_valid=p_output_valid; assign m_scale=p_scale[p_retire];
    assign m_last=p_last[p_retire] && p_output_index==31;
    assign m_tag=tags[p_context[p_retire]];
    integer i;
    always @(posedge clk)begin
        if(!rst_n)begin
            for(i=0;i<4;i=i+1)begin state[i]<=FREE;errors[i]<=0;sources[i]<=0;end
            input_used<=0;exponent_used<=0;context_has_exp<=0;input_allocate<=0;exponent_allocate<=0;
            allocate<=0;retire<=0;exp_pointer<=0;recip_pointer<=0;norm_pointer<=0;
            loading<=0;load_context<=0;load_index<=0;admission_wait<=0;
            exp_active<=0;exp_read_valid<=0;exp_context<=0;exp_issue<=0;exp_read_index<=0;
            exp_sum<=0;exp_ibank<=0;exp_ebank<=0;
            recip_phase<=0;recip_context<=0;denominator<=0;dividend<=0;quotient<=0;
            reciprocal_remainder<=0;div_count<=0;
            norm_active<=0;norm_read_valid<=0;norm_context<=0;norm_issue<=0;
            norm_read_index<=0;norm_ebank<=0;
            p_ready<=0;p_allocate<=0;p_retire<=0;p_input_index<=0;p_output_index<=0;
            p_maximum<=0;p_last<=0;p_issue_index<=0;p_output_valid<=0;
        end else begin
            if(admission_wait!=0)admission_wait<=admission_wait-1'b1;
            if(cmd_valid && cmd_ready)begin
                admission_wait<=127;
                tags[allocate]<=cmd_tag; errors[allocate]<=0;sources[allocate]<=0;
                context_has_exp[allocate]<=0;
                state[allocate]<=LOAD; input_bank[allocate]<=input_allocate;
                input_used[input_allocate]<=1; input_allocate<=!input_allocate;
                load_context<=allocate;allocate<=allocate+1'b1;loading<=1;load_index<=0;
            end
            if(s_valid && s_ready)begin
                if(s_last!=(load_index==98) || input_error!=0)begin
                    errors[load_context]<=s_last!=(load_index==98) ? 3'd1 : input_error==1 ? 3'd3 : 3'd4;
                    sources[load_context]<=s_last!=(load_index==98) ? 2'd0 : 2'd1;
                    state[load_context]<=EXP_READY;loading<=0;
                end else begin
                    if(load_index==0 || input_code>maxima[load_context])maxima[load_context]<=input_code;
                    if(load_index==98)begin state[load_context]<=EXP_READY;loading<=0;end
                    else load_index<=load_index+1'b1;
                end
            end
            // Synchronous row-bank read. Once primed, one item per clock.
            exp_read_valid<=exp_active && exp_issue<99;
            if(exp_active && exp_issue<99)begin
                exp_read_index<=exp_issue;exp_issue<=exp_issue+1'b1;
            end
            if(!exp_active && state[exp_pointer]==EXP_READY)begin
                if(errors[exp_pointer]!=0)begin
                    input_used[input_bank[exp_pointer]]<=0;
                    state[exp_pointer]<=RECIP_READY;exp_pointer<=exp_pointer+1'b1;
                end else if(!exponent_used[exponent_allocate])begin
                    exp_context<=exp_pointer;exp_ibank<=input_bank[exp_pointer];
                    exp_ebank<=exponent_allocate;exponent_bank[exp_pointer]<=exponent_allocate;
                    context_has_exp[exp_pointer]<=1;
                    exponent_used[exponent_allocate]<=1;exponent_allocate<=!exponent_allocate;
                    exp_active<=1;exp_issue<=0;exp_sum<=0;state[exp_pointer]<=EXP;
                end
            end
            if(exp_read_valid)begin
                exp_sum<=exp_sum+exp_value;
                if(exp_read_index==98)begin
                    denominators[exp_context]<=exp_sum+exp_value;
                    input_used[exp_ibank]<=0;state[exp_context]<=RECIP_READY;
                    exp_active<=0;exp_pointer<=exp_pointer+1'b1;
                end
            end
            if(recip_phase==0 && state[recip_pointer]==RECIP_READY)begin
                if(errors[recip_pointer]!=0)begin state[recip_pointer]<=NORM_READY;recip_pointer<=recip_pointer+1'b1;end
                else if(denominators[recip_pointer]<31'd16777216 || denominators[recip_pointer]>31'd1660944384)begin
                    errors[recip_pointer]<=2;state[recip_pointer]<=NORM_READY;recip_pointer<=recip_pointer+1'b1;
                end else begin
                    recip_context<=recip_pointer;denominator<=denominators[recip_pointer];
                    dividend<=55'h40000000000000;quotient<=0;reciprocal_remainder<=0;
                    div_count<=54;recip_phase<=1;state[recip_pointer]<=RECIP;
                end
            end else if(recip_phase==1)begin
                dividend<={dividend[53:0],1'b0};quotient<={quotient[53:0],subtract};reciprocal_remainder<=next_remainder[30:0];
                if(div_count==0)recip_phase<=2;else div_count<=div_count-1'b1;
            end else if(recip_phase==2)begin
                if(|quotient[54:31])errors[recip_context]<=2;
                reciprocals[recip_context]<=quotient[30:0]+reciprocal_up;
                state[recip_context]<=NORM_READY;recip_pointer<=recip_pointer+1'b1;recip_phase<=0;
            end
            // Synchronous exponent read with a one-entry elastic read register.
            if(norm_issue_read)begin
                norm_read_index<=norm_issue;
                norm_issue<=norm_issue+1'b1;norm_read_valid<=1;
            end else if(norm_accept)norm_read_valid<=0;
            if(!norm_active && state[norm_pointer]==NORM_READY)begin
                if(errors[norm_pointer]!=0)begin
                    if(context_has_exp[norm_pointer])
                        exponent_used[exponent_bank[norm_pointer]]<=0;
                    state[norm_pointer]<=COMPLETE;norm_pointer<=norm_pointer+1'b1;
                end else begin
                    norm_context<=norm_pointer;norm_ebank<=exponent_bank[norm_pointer];
                    norm_active<=1;norm_issue<=0;state[norm_pointer]<=NORM;
                end
            end
            if(norm_accept)begin
                p_maximum<=next_p_max;
                if(p_input_index==31 || norm_read_index==98)begin
                    p_ready[p_allocate]<=1;p_scale[p_allocate]<=probability_scale(next_p_max);
                    p_context[p_allocate]<=norm_context;p_last[p_allocate]<=norm_read_index==98;
                    p_length[p_allocate]<={1'b0,p_input_index}+1'b1;
                    p_allocate<=!p_allocate;p_input_index<=0;p_maximum<=0;
                end else p_input_index<=p_input_index+1'b1;
                if(norm_read_index==98)begin
                    exponent_used[norm_ebank]<=0;state[norm_context]<=DRAIN;
                    norm_active<=0;norm_pointer<=norm_pointer+1'b1;
                end
            end
            if(p_output_advance)begin
                p_output_valid<=p_read_issue;
                if(p_read_issue)begin
                    p_output_index<=p_issue_index[4:0];
                    p_issue_index<=p_issue_index+1'b1;
                end
            end
            if(m_valid && m_ready)begin
                if(p_output_index==31)begin
                    p_ready[p_retire]<=0;p_output_index<=0;p_retire<=!p_retire;
                    p_issue_index<=0;p_output_valid<=0;
                    if(p_last[p_retire])state[p_context[p_retire]]<=COMPLETE;
                end
            end
            if(status_valid && status_ready)begin state[retire]<=FREE;retire<=retire+1'b1;end
        end
    end
`ifndef SYNTHESIS
    always @(posedge clk)if(rst_n)begin
        if(norm_accept && probability>65536)$fatal(1,"Softmax probability invariant");
        if(exp_read_valid && !exponent_used[exp_ebank])$fatal(1,"Softmax unowned exponent write");
        if(norm_read_valid && !exponent_used[norm_ebank])$fatal(1,"Softmax unowned exponent read");
        if(s_valid && s_ready && exp_active && exp_issue<99 && input_bank[load_context]==exp_ibank)
            $fatal(1,"Softmax input bank read/write port collision");
        if(exp_read_valid && norm_issue_read && exp_ebank==norm_ebank)
            $fatal(1,"Softmax exponent bank read/write port collision");
    end
`endif
endmodule
