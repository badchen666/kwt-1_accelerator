`timescale 1ns/1ps
// SRAM-macro candidate: all X, normalized and gamma/beta payload arrays
// instantiate SMIC40 macros through pipeline_sram_1r1w. 2 row contexts,
// independently scheduled online statistics/inverse/affine.
// Online S1/S2 with exact rounded-mean correction. Parameters are transactionally
// versioned and immutable while a referenced row remains in flight.
module ln64_pipe_sram #(parameter PARAMETER_LAYOUT=1)(
    input wire clk,rst_n,
    input wire p_valid,output wire p_ready,input wire p_set,
    input wire [31:0] p_version,input wire [6:0] p_index,
    input wire [31:0] p_data,input wire p_last,
    output reg p_status_valid,input wire p_status_ready,
    output reg [2:0] p_status_code,output reg p_status_set,
    input wire cmd_valid,output wire cmd_ready,input wire [31:0] cmd_tag,
    input wire cmd_set,input wire [31:0] cmd_version,
    input wire s_valid,output wire s_ready,input wire [31:0] s_data,input wire s_last,
    output wire m_valid,input wire m_ready,output wire [31:0] m_data,m_tag,
    output wire m_last,status_valid,input wire status_ready,
    output wire [31:0] status_tag,output wire [2:0] status_code,status_source
);
    localparam FREE=0,LOAD=1,VREADY=2,VBUSY=3,IREADY=4,IBUSY=5,NREADY=6,NBUSY=7,DONE=8;
    wire ln_clk;
    reg [3:0] state[0:1];
    reg [31:0] tags[0:1]; reg sets[0:1],referenced[0:1];
    reg [2:0] errors[0:1],sources[0:1];
    reg signed [31:0] means[0:1]; reg [46:0] variances[0:1]; reg [31:0] reciprocals[0:1];
    reg [0:0] allocate,retire,vbank,ibank,nbank,load_bank;
    reg loading,vbusy; reg [5:0] input_index; reg signed [37:0] sum;
    reg [1:0] parameter_valid; reg [31:0] versions[0:1]; reg [2:0] references[0:1];
    reg parameter_loading,parameter_set; reg [31:0] parameter_version; reg [6:0] parameter_index;
    `include "ln64_functions.svh"
    // Preserve the original variance RNE/epsilon boundary before RNE16.
    function automatic [46:0] variance_q32(input [69:0] value);
        reg [63:0] old_variance; reg [47:0] q;
        begin
            old_variance=variance_rne(value);q=old_variance>>16;
            if(old_variance[15:0]>16'd32768 || (old_variance[15:0]==16'd32768 && q[0]))q=q+1'b1;
            variance_q32=q[46:0];
        end
    endfunction
    wire [31:0] p_magnitude={1'b0,p_data[30:0]};
    wire p_range=p_magnitude>32'h40000000 || (p_magnitude==32'h40000000 && !p_data[31]);
    wire p_frame=p_last!=(p_index==127) ||
        (parameter_loading ? (p_set!=parameter_set || p_version!=parameter_version || p_index!=parameter_index) : p_index!=0);
    wire [2:0] p_error=p_frame ? 3'd1 : p_data[30:23]==255 ? 3'd2 : p_range ? 3'd3 : 3'd0;
    assign cmd_ready=!loading && state[allocate]==FREE && !parameter_loading && !p_valid;
    wire command_accept=cmd_valid && cmd_ready;
    wire command_reference=parameter_valid[cmd_set] && versions[cmd_set]==cmd_version;
    // One shared square multiplier/accumulator. Finish both correction
    // products before accepting the next row's first square.
    assign s_ready=loading && !vbusy && state[vbank]!=VREADY;
    assign status_valid=state[retire]==DONE;
    assign status_tag=tags[retire]; assign status_code=errors[retire]; assign status_source=sources[retire];
    wire status_pop=status_valid && status_ready;
    wire [2:0] input_error=s_last!=(input_index==63) ? 3'd1 : s_data[30:23]==255 ? 3'd2 :
        (s_data[30:0]>31'h43000000 || (s_data[30:0]==31'h43000000 && !s_data[31])) ? 3'd3 : 3'd0;
    wire signed [31:0] decoded=decode(s_data,1'b0);
    wire signed [37:0] next_sum=sum+{{6{decoded[31]}},decoded};
    wire load_write=s_valid && s_ready && input_error==0;

    // Online S2 replaces the variance SRAM scan. The original 70-bit
    // accumulator is global, with its owner retained until correction ends.
    reg signed [6:0] mean_delta; reg [69:0] square_sum;
    reg nbusy,nmode,nvalid,avalid; reg [6:0] nissued,aissued;
    reg [5:0] nindex,aindex;
    wire nread=nbusy && !nmode && nissued<64;
    wire signed [31:0] xq[0:1];
    genvar bank;
    generate for(bank=0;bank<2;bank=bank+1)begin : x_banks
        pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(64),.DUAL_PORT(0)) memory(
            .clk(ln_clk),.read_en(nread && nbank==bank),.read_address(nissued[5:0]),.read_data(xq[bank]),
            .write_en(load_write && load_bank==bank),.write_address(input_index),
            .write_data(decoded),.write_mask(32'hffffffff));
    end endgenerate
    wire correction_d=!vbusy && state[vbank]==VREADY;
    wire stats_active=vbusy || correction_d || load_write;
    wire signed [31:0] stats_a=stats_active ? ((vbusy || correction_d) ? means[vbank] : decoded) : 32'sd0;
    wire signed [31:0] stats_b=stats_active ? (vbusy ? means[vbank] : correction_d ? {{25{mean_delta[6]}},mean_delta} : decoded) : 32'sd0;
    wire signed [63:0] stats_product=stats_a*stats_b;
    wire [69:0] input_squares=(input_index==0 ? 70'd0 : square_sum)+{6'd0,stats_product};
    // U=S2-2*m*d=T+64*m*m, followed by T=U-64*m*m. Both
    // registered values are nonnegative, including mean rounding ties.
    wire signed [71:0] corrected_d=$signed({2'b0,square_sum})-($signed({{8{stats_product[63]}},stats_product})<<<1);
    wire signed [71:0] corrected_m=$signed({2'b0,square_sum})-($signed({8'd0,stats_product})<<<6);
    wire signed [31:0] input_mean=mean_rne(next_sum);
    wire signed [37:0] input_delta=next_sum-($signed({{6{input_mean[31]}},input_mean})<<<6);

    // Q32 variance / R22 inverse: exact 77-step division and 32-step square root.
    localparam DIVIDE=0,SQRT_INIT=1,SQUARE_ROOT=2,ROUND_ROOT=3;
    reg ibusy; reg [1:0] istate; reg [6:0] division_index;
    reg [76:0] quotient; reg [47:0] division_remainder;
    reg [63:0] radicand; reg [31:0] root; reg [33:0] sqrt_remainder; reg [5:0] sqrt_index;
    wire [47:0] division_shift=(division_remainder<<1)|{47'd0,(division_index==76)};
    wire [33:0] sqrt_shift=(sqrt_remainder<<2)|{32'd0,radicand[sqrt_index*2+:2]};
    wire [33:0] sqrt_trial={root,2'b01};
    wire round_up=sqrt_remainder>{2'd0,root} || (sqrt_remainder=={2'd0,root} &&
        ({division_remainder,2'b00}>{3'd0,variances[ibank]} ||
        ({division_remainder,2'b00}=={3'd0,variances[ibank]} && root[0])));
    wire [32:0] rounded_root={1'b0,root}+round_up;

    // N3 has a separate multiplier from N1. Its first pass writes rounded
    // normalized values; its second pass reads them and resident gamma/beta.
    wire signed [28:0] normalized_q;
    wire signed [31:0] gamma_q,beta_q;
    reg product_valid;
    wire affine_advance=!product_valid || m_ready;
    wire affine_read_advance=!avalid || affine_advance;
    wire aread=nbusy && nmode && aissued<64 && affine_read_advance;
    wire signed [32:0] ndifference=$signed({xq[nbank][31],xq[nbank]})-$signed({means[nbank][31],means[nbank]});
    wire signed [32:0] multiplier_a=nmode ? {{4{normalized_q[28]}},normalized_q} : ndifference;
    wire signed [32:0] multiplier_b=nmode ? {gamma_q[31],gamma_q} : {1'b0,reciprocals[nbank]};
    // One shared-product stage. nmode/nbank remain owned until its
    // last result is consumed; the affine SRAM response has a separate
    // elastic valid, so output stalls never overwrite an unread operand.
    wire signed [65:0] raw_product=multiplier_a*multiplier_b;
    reg signed [65:0] product;
    reg signed [31:0] product_beta;
    reg [5:0] product_index;
    wire signed [44:0] normal_value=rne30($signed({{9{product[65]}},product})<<<8);
    wire signed [74:0] affine_value=$signed({{9{product[65]}},product})+($signed({{43{product_beta[31]}},product_beta})<<<24);
    wire signed [44:0] affine_rounded=rne30(affine_value);
    wire normal_error=normal_value!=$signed({{16{normal_value[28]}},normal_value[28:0]});
    wire affine_error=affine_rounded!=$signed({{13{affine_rounded[31]}},affine_rounded[31:0]});
    assign m_valid=nbusy && nmode && product_valid && !affine_error;
    assign m_data=fp32(affine_rounded[31:0]); assign m_tag=tags[nbank]; assign m_last=product_index==63;
    // The exact product is registered before the existing RNE and
    // affine beta addition. No arithmetic rounding point is changed.
    pipeline_sram_1r1w #(.WIDTH(29),.DEPTH(64),.DUAL_PORT(0)) normalized_memory(
        .clk(ln_clk),.read_en(aread),.read_address(aissued[5:0]),.read_data(normalized_q),
        .write_en(nbusy && !nmode && product_valid && !normal_error),.write_address(product_index),
        .write_data(normal_value[28:0]),.write_mask(29'h1fffffff));
    // The affine stage owns the SRAM output until it moves its operand into
    // the product register. A single-port write invalidates the output latch.
    wire parameter_port_busy = aread || (avalid && !affine_advance);
    assign p_ready = !p_status_valid && (parameter_loading || references[p_set] == 0)
        && (PARAMETER_LAYOUT == 0 || !parameter_port_busy);
    wire parameter_write = rst_n && p_valid && p_ready && p_error == 0;
    wire [6:0] parameter_write_address = {p_set, p_index[5:0]};
    wire [6:0] parameter_read_address = {sets[nbank], aissued[5:0]};
    wire [31:0] parameter_data = decode(p_data, 1'b1);

    generate if (PARAMETER_LAYOUT == 2) begin : packed_parameters
        wire [63:0] write_mask = p_index[6] ? 64'hffffffff00000000 : 64'h00000000ffffffff;
        pipeline_sram_1r1w #(.WIDTH(64), .DEPTH(128), .DUAL_PORT(0)) parameters(
            .clk(ln_clk), .read_en(aread), .read_address(parameter_read_address),
            .read_data({beta_q, gamma_q}), .write_en(parameter_write),
            .write_address(parameter_write_address), .write_data({2{parameter_data}}),
            .write_mask(write_mask)
        );
    end else begin : split_parameters
        pipeline_sram_1r1w #(.WIDTH(32), .DEPTH(128), .DUAL_PORT(PARAMETER_LAYOUT == 0)) gamma_memory(
            .clk(ln_clk), .read_en(aread), .read_address(parameter_read_address), .read_data(gamma_q),
            .write_en(parameter_write && !p_index[6]), .write_address(parameter_write_address),
            .write_data(parameter_data), .write_mask(32'hffffffff)
        );
        pipeline_sram_1r1w #(.WIDTH(32), .DEPTH(128), .DUAL_PORT(PARAMETER_LAYOUT == 0)) beta_memory(
            .clk(ln_clk), .read_en(aread), .read_address(parameter_read_address), .read_data(beta_q),
            .write_en(parameter_write && p_index[6]), .write_address(parameter_write_address),
            .write_data(parameter_data), .write_mask(32'hffffffff)
        );
    end endgenerate

`ifndef SYNTHESIS
    wire ln_core_active = !rst_n || p_valid || p_status_valid || parameter_loading ||
                          cmd_valid || loading || vbusy || ibusy || nbusy ||
                          (state[0] != FREE) || (state[1] != FREE);
    GENERIC_CLOCKGATE_RVT u_ln_core_gate (
        .CK(clk), .E(ln_core_active), .SE(1'b0), .ECK(ln_clk)
    );
    always @(posedge ln_clk) begin
        if (rst_n && PARAMETER_LAYOUT != 0 && parameter_write && parameter_port_busy)
            $fatal(1, "LN SP write overwrote an affine operand");
    end
`endif
    integer i;
    always @(posedge ln_clk)begin
        if(!rst_n)begin
            allocate<=0;retire<=0;vbank<=0;ibank<=0;nbank<=0;loading<=0;input_index<=0;load_bank<=0;sum<=0;
            vbusy<=0;mean_delta<=0;square_sum<=0;
            ibusy<=0;istate<=DIVIDE;division_index<=0;quotient<=0;division_remainder<=0;
            radicand<=0;root<=0;sqrt_remainder<=0;sqrt_index<=0;
            nbusy<=0;nmode<=0;nvalid<=0;avalid<=0;nissued<=0;aissued<=0;nindex<=0;aindex<=0;
            product<=0;product_beta<=0;product_index<=0;product_valid<=0;
            parameter_valid<=0;parameter_loading<=0;parameter_set<=0;parameter_version<=0;parameter_index<=0;
            p_status_valid<=0;p_status_code<=0;p_status_set<=0;
            references[0]<=0;references[1]<=0;
            for(i=0;i<2;i=i+1)begin state[i]<=FREE;referenced[i]<=0;errors[i]<=0;sources[i]<=0;end
        end else begin
            if(p_status_valid && p_status_ready)p_status_valid<=0;
            if(p_valid && p_ready)begin
                if(!parameter_loading)begin
                    parameter_valid[p_set]<=0;parameter_set<=p_set;parameter_version<=p_version;
                end
                if(p_error!=0 || p_last)begin
                    p_status_valid<=1;p_status_code<=p_error;p_status_set<=parameter_loading ? parameter_set : p_set;
                    parameter_loading<=0;
                    if(p_error==0)begin parameter_valid[p_set]<=1;versions[p_set]<=p_version;end
                end else begin parameter_loading<=1;parameter_index<=p_index+1'b1;end
            end
            for(i=0;i<2;i=i+1)begin
                case({command_accept && command_reference && cmd_set==i,status_pop && referenced[retire] && sets[retire]==i})
                    2'b10:references[i]<=references[i]+1'b1;
                    2'b01:references[i]<=references[i]-1'b1;
                    default:references[i]<=references[i];
                endcase
            end
            if(command_accept)begin
                tags[allocate]<=cmd_tag;sets[allocate]<=cmd_set;referenced[allocate]<=command_reference;
                errors[allocate]<=command_reference ? 0 : 5;sources[allocate]<=command_reference ? 0 : 5;
                allocate<=allocate+1'b1;
                if(command_reference)begin loading<=1;load_bank<=allocate;input_index<=0;sum<=0;state[allocate]<=LOAD;end
                else state[allocate]<=VREADY;
            end
            if(s_valid && s_ready)begin
                if(input_error!=0)begin
                    errors[load_bank]<=input_error;sources[load_bank]<=3;state[load_bank]<=VREADY;loading<=0;
                end else begin
                    sum<=next_sum;square_sum<=input_squares;
                    if(input_index==63)begin means[load_bank]<=input_mean;mean_delta<=input_delta[6:0];state[load_bank]<=VREADY;loading<=0;end
                    else input_index<=input_index+1'b1;
                end
            end
            if(!vbusy && state[vbank]==VREADY)begin
                if(errors[vbank]!=0)begin state[vbank]<=IREADY;vbank<=vbank+1'b1;end
                else begin
                    state[vbank]<=VBUSY;vbusy<=1;square_sum<=corrected_d[69:0];
                end
            end else if(vbusy)begin
                variances[vbank]<=variance_q32(corrected_m[69:0]);state[vbank]<=IREADY;
                vbank<=vbank+1'b1;vbusy<=0;
            end
            if(!ibusy && state[ibank]==IREADY)begin
                if(errors[ibank]!=0)begin state[ibank]<=NREADY;ibank<=ibank+1'b1;end
                else begin
                    state[ibank]<=IBUSY;ibusy<=1;istate<=DIVIDE;division_index<=76;quotient<=0;division_remainder<=0;
                end
            end else if(ibusy)case(istate)
                DIVIDE:begin
                    if(division_shift>={1'b0,variances[ibank]})begin division_remainder<=division_shift-{1'b0,variances[ibank]};quotient[division_index]<=1;end
                    else division_remainder<=division_shift;
                    if(division_index==0)istate<=SQRT_INIT;else division_index<=division_index-1'b1;
                end
                SQRT_INIT:begin
                    if(quotient[76:64]!=0)begin errors[ibank]<=4;sources[ibank]<=4;state[ibank]<=NREADY;ibank<=ibank+1'b1;ibusy<=0;end
                    else begin radicand<=quotient[63:0];root<=0;sqrt_remainder<=0;sqrt_index<=31;istate<=SQUARE_ROOT;end
                end
                SQUARE_ROOT:begin
                    if(sqrt_shift>=sqrt_trial)begin sqrt_remainder<=sqrt_shift-sqrt_trial;root<=(root<<1)|1'b1;end
                    else begin sqrt_remainder<=sqrt_shift;root<=root<<1;end
                    if(sqrt_index==0)istate<=ROUND_ROOT;else sqrt_index<=sqrt_index-1'b1;
                end
                ROUND_ROOT:begin
                    if(rounded_root[32] || rounded_root==0)begin errors[ibank]<=4;sources[ibank]<=4;end
                    else reciprocals[ibank]<=rounded_root[31:0];
                    state[ibank]<=NREADY;ibank<=ibank+1'b1;ibusy<=0;
                end
            endcase
            if(!nbusy && state[nbank]==NREADY)begin
                if(errors[nbank]!=0)begin state[nbank]<=DONE;nbank<=nbank+1'b1;end
                else begin
                    state[nbank]<=NBUSY;nbusy<=1;nmode<=0;nissued<=0;nvalid<=0;avalid<=0;product_valid<=0;
                end
            end else if(nbusy && !nmode)begin
                nvalid<=nread;product_valid<=nvalid;
                if(nread)begin nissued<=nissued+1'b1;nindex<=nissued[5:0];end
                if(nvalid)begin product<=raw_product;product_index<=nindex;end
                if(product_valid)begin
                    if(normal_error)begin
                        errors[nbank]<=4;sources[nbank]<=4;state[nbank]<=DONE;
                        nbank<=nbank+1'b1;nbusy<=0;nvalid<=0;avalid<=0;product_valid<=0;
                    end else if(product_index==63)begin
                        nmode<=1;nvalid<=0;aissued<=0;avalid<=0;product_valid<=0;
                    end
                end
            end else if(nbusy && nmode)begin
                if(affine_read_advance)begin
                    avalid<=aread;
                    if(aread)begin aissued<=aissued+1'b1;aindex<=aissued[5:0];end
                end
                if(affine_advance)begin
                    product_valid<=avalid;
                    if(avalid)begin
                        product<=raw_product;product_beta<=beta_q;product_index<=aindex;
                    end
                end
                if(product_valid && (m_ready || affine_error))begin
                    if(affine_error || product_index==63)begin
                        if(affine_error)begin errors[nbank]<=4;sources[nbank]<=4;end
                        state[nbank]<=DONE;nbank<=nbank+1'b1;nbusy<=0;avalid<=0;product_valid<=0;
                    end
                end
            end
            if(status_pop)begin state[retire]<=FREE;referenced[retire]<=0;retire<=retire+1'b1;end
        end
    end
`ifndef SYNTHESIS
    always @(posedge ln_clk)if(rst_n)begin
        if(load_write && nread && nbank==load_bank)$fatal(1,"LN X bank write collision");
        if(load_write && input_index==63 && (input_delta < -38'sd32 || input_delta > 38'sd32))$fatal(1,"LN rounded-mean delta overflow");
        if(correction_d && errors[vbank]==0 && (corrected_d<0 || corrected_d[71:70]!=0))$fatal(1,"LN online first correction overflow");
        if(vbusy && (corrected_m<0 || corrected_m[71:70]!=0))$fatal(1,"LN online final correction overflow");
        if(references[0]>2 || references[1]>2)$fatal(1,"LN parameter credit leak");
    end
`endif
endmodule
