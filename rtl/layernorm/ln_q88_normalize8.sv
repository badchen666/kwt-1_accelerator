// Four-lane elastic C -> N -> affine -> Y pipeline (two rows x two columns).
module ln_q88_normalize8 (
    input wire clk,input wire rst_n,input wire x_valid,output wire x_ready,
    input wire [63:0] x_data,input wire [5:0] x_row_group,input wire [1:0] x_row_valid,
    input wire [4:0] x_pair_index,input wire x_last,input wire [1:0] x_slot,
    input wire [43:0] context_s,input wire [35:0] context_r,input wire [1:0] context_constant,
    input wire [5:0] context_error,input wire [1023:0] gamma_flat,input wire [1023:0] beta_flat,
    output wire y_valid,input wire y_ready,output reg [63:0] y_data,
    output reg [35:0] y_n_data,output reg [5:0] y_row_group,output reg [1:0] y_row_valid,
    output reg [4:0] y_pair_index,output reg y_last,output reg [3:0] y_error,output wire busy
);
    function automatic signed [28:0] rne42_13(input signed [41:0] value);
        reg [41:0] magnitude;reg [28:0] quotient;reg [12:0] remainder;reg signed [28:0] signed_quotient;
        begin
            magnitude=value[41]?(~value+1'b1):value;quotient=magnitude[41:13];remainder=magnitude[12:0];
            if((remainder>13'd4096)||((remainder==13'd4096)&&quotient[0]))quotient=quotient+1'b1;
            signed_quotient=$signed(quotient);rne42_13=value[41]?-signed_quotient:signed_quotient;
        end
    endfunction
    function automatic signed [23:0] rne35_12(input signed [34:0] value);
        reg [34:0] magnitude;reg [22:0] quotient;reg [11:0] remainder;reg signed [23:0] signed_quotient;
        begin
            magnitude=value[34]?(~value+1'b1):value;quotient=magnitude[34:12];remainder=magnitude[11:0];
            if((remainder>12'd2048)||((remainder==12'd2048)&&quotient[0]))quotient=quotient+1'b1;
            signed_quotient=$signed({1'b0,quotient});rne35_12=value[34]?-signed_quotient:signed_quotient;
        end
    endfunction
    reg valid0,valid1,valid2,valid3;
    wire ready3=!valid3||y_ready,ready2=!valid2||ready3,ready1=!valid1||ready2,ready0=!valid0||ready1;
    assign x_ready=ready0;
    reg signed [22:0] centered0[0:3];reg [17:0] reciprocal0[0:3];
    reg signed [15:0] gamma0[0:3],beta0[0:3],gamma1[0:3],beta1[0:3];
    reg [3:0] constant0,row_valid0,constant1,row_valid1,row_valid2,normalized_error2;
    reg [2:0] context_error0[0:3],context_error1[0:3],context_error2[0:3];
    reg signed [41:0] product1[0:3];reg signed [17:0] normalized2[0:3];reg signed [34:0] affine2[0:3];
    reg [5:0] row_group0,row_group1,row_group2;reg [4:0] pair0,pair1,pair2;reg last0,last1,last2;
    reg signed [15:0] selected_gamma[0:3],selected_beta[0:3];
    reg signed [28:0] normalized_next[0:3];reg signed [34:0] affine_next[0:3];
    reg normalized_range_next[0:3];reg signed [23:0] output_next[0:3];
    integer lane,column;
    always @*begin
        for(lane=0;lane<4;lane=lane+1)begin
            column=x_pair_index*2+(lane&1);
            selected_gamma[lane]=$signed(gamma_flat[column*16+:16]);selected_beta[lane]=$signed(beta_flat[column*16+:16]);
            normalized_next[lane]=constant1[lane]?29'sd0:rne42_13(product1[lane]);
            normalized_range_next[lane]=!constant1[lane]&&
                ((normalized_next[lane]>29'sd131071)||(normalized_next[lane]<-29'sd131072));
            affine_next[lane]=$signed(normalized_next[lane][17:0])*$signed(gamma1[lane])+
                $signed({{7{beta1[lane][15]}},beta1[lane],12'b0});
            output_next[lane]=rne35_12(affine2[lane]);
        end
    end
    assign y_valid=valid3;assign busy=valid0||valid1||valid2||valid3;
    integer row;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            valid0<=0;valid1<=0;valid2<=0;valid3<=0;row_group0<=0;row_group1<=0;row_group2<=0;
            pair0<=0;pair1<=0;pair2<=0;last0<=0;last1<=0;last2<=0;
            constant0<=0;constant1<=0;row_valid0<=0;row_valid1<=0;row_valid2<=0;normalized_error2<=0;
            y_data<=0;y_n_data<=0;y_row_group<=0;y_row_valid<=0;y_pair_index<=0;y_last<=0;y_error<=0;
            for(lane=0;lane<4;lane=lane+1)begin
                centered0[lane]<=0;reciprocal0[lane]<=0;gamma0[lane]<=0;beta0[lane]<=0;context_error0[lane]<=0;
                product1[lane]<=0;gamma1[lane]<=0;beta1[lane]<=0;context_error1[lane]<=0;
                normalized2[lane]<=0;affine2[lane]<=0;context_error2[lane]<=0;
            end
        end else begin
            if(ready0)begin
                valid0<=x_valid;
                if(x_valid)begin
                    row_group0<=x_row_group;pair0<=x_pair_index;last0<=x_last;
                    for(lane=0;lane<4;lane=lane+1)begin
                        row=lane>>1;constant0[lane]<=context_constant[row];row_valid0[lane]<=x_row_valid[row];
                        centered0[lane]<=$signed({x_data[lane*16+15],x_data[lane*16+:16],6'b0})-
                            $signed({context_s[row*22+21],context_s[row*22+:22]});
                        reciprocal0[lane]<=context_r[row*18+:18];gamma0[lane]<=selected_gamma[lane];beta0[lane]<=selected_beta[lane];
                        context_error0[lane]<=context_error[row*3+:3];
                    end
                end
            end
            if(ready1)begin
                valid1<=valid0;
                if(valid0)begin
                    row_group1<=row_group0;pair1<=pair0;last1<=last0;constant1<=constant0;row_valid1<=row_valid0;
                    for(lane=0;lane<4;lane=lane+1)begin
                        product1[lane]<=centered0[lane]*$signed({1'b0,reciprocal0[lane]});gamma1[lane]<=gamma0[lane];
                        beta1[lane]<=beta0[lane];context_error1[lane]<=context_error0[lane];
                    end
                end
            end
            if(ready2)begin
                valid2<=valid1;
                if(valid1)begin
                    row_group2<=row_group1;pair2<=pair1;last2<=last1;row_valid2<=row_valid1;
                    for(lane=0;lane<4;lane=lane+1)begin
                        normalized2[lane]<=normalized_range_next[lane]?0:normalized_next[lane][17:0];
                        affine2[lane]<=affine_next[lane];normalized_error2[lane]<=normalized_range_next[lane];
                        context_error2[lane]<=context_error1[lane];
                    end
                end
            end
            if(ready3)begin
                valid3<=valid2;
                if(valid2)begin
                    y_row_group<=row_group2;y_pair_index<=pair2;y_last<=last2;
                    for(lane=0;lane<4;lane=lane+1)begin
                        row=lane>>1;
                        if(!row_valid2[lane])begin y_data[lane*16+:16]<=0;y_n_data[lane*18+:18]<=0;y_error[lane]<=0;end
                        else begin
                            y_data[lane*16+:16]<=((output_next[lane]>24'sd32767)||(output_next[lane]<-24'sd32768))?0:output_next[lane][15:0];
                            y_n_data[lane*18+:18]<=normalized2[lane];
                            y_error[lane]<=normalized_error2[lane]||(context_error2[lane]!=0)||
                                (output_next[lane]>24'sd32767)||(output_next[lane]<-24'sd32768);
                        end
                        if((lane&1)==0)y_row_valid[row]<=row_valid2[lane];
                    end
                end
            end
        end
    end
    wire unused_slot=&{1'b0,x_slot};
endmodule
