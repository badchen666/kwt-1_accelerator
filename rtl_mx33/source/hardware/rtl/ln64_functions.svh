    function automatic signed [31:0] decode(input [31:0] value,input param);
        reg [31:0] magnitude,rounded,remaining,half;
        integer shift,right_shift;
        begin
            magnitude={8'd0,1'b1,value[22:0]};shift=$unsigned(value[30:23])-(param ? 120 : 126);
            if(value[30:23]==0)rounded=0;
            else if(shift>=0)rounded=magnitude<<shift;
            else begin
                right_shift=-shift;
                if(right_shift>=25)rounded=0;
                else begin
                    rounded=magnitude>>right_shift;remaining=magnitude&((32'd1<<right_shift)-1'b1);
                    half=32'd1<<(right_shift-1);
                    if(remaining>half || (remaining==half && rounded[0]))rounded=rounded+1'b1;
                end
            end
            decode=value[31] ? -$signed(rounded) : $signed(rounded);
        end
    endfunction
    function automatic signed [31:0] mean_rne(input signed [37:0] value);
        reg [37:0] magnitude,q;
        begin
            magnitude=value<0 ? -value : value;q=magnitude>>6;
            if(magnitude[5:0]>32 || (magnitude[5:0]==32 && q[0]))q=q+1'b1;
            mean_rne=value<0 ? -$signed(q[31:0]) : $signed(q[31:0]);
        end
    endfunction
    function automatic [63:0] variance_rne(input [69:0] value);
        reg [69:0] q;
        begin
            q=value>>6;if(value[5:0]>32 || (value[5:0]==32 && q[0]))q=q+1'b1;
            variance_rne=q[63:0]+64'd281474977;
        end
    endfunction
    function automatic signed [44:0] rne30(input signed [74:0] value);
        reg [74:0] magnitude,q;
        begin
            magnitude=value<0 ? -value : value;q=magnitude>>30;
            if(magnitude[29:0]>30'd536870912 || (magnitude[29:0]==30'd536870912 && q[0]))q=q+1'b1;
            rne30=value<0 ? -$signed(q[44:0]) : $signed(q[44:0]);
        end
    endfunction
    function automatic [31:0] fp32(input signed [31:0] value);
        reg [31:0] magnitude,remaining,half;
        reg [32:0] significand;
        reg [7:0] exponent;
        integer i,msb,shift;
        begin
            magnitude=value<0 ? -value : value;msb=0;
            for(i=0;i<32;i=i+1)if(magnitude[i])msb=i;
            exponent=msb+103;
            if(msb<=23)significand={1'b0,magnitude}<<(23-msb);
            else begin
                shift=msb-23;significand={1'b0,magnitude}>>shift;
                remaining=magnitude&((32'd1<<shift)-1'b1);half=32'd1<<(shift-1);
                if(remaining>half || (remaining==half && significand[0]))significand=significand+1'b1;
                if(significand[24])begin significand=significand>>1;exponent=exponent+1'b1;end
            end
            fp32=magnitude==0 ? 32'd0 : {value[31],exponent,significand[22:0]};
        end
    endfunction

