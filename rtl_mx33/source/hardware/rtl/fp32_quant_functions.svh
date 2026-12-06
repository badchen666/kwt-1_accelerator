    function automatic [7:0] block_scale(input [30:0] magnitude);
        integer value;
        begin
            value={1'b0,magnitude[30:23]}-8+(magnitude[22:0]>23'h600000);
            block_scale=magnitude==0 ? 8'd127 : value<0 ? 8'd0 : value[7:0];
        end
    endfunction
    function automatic [7:0] element_byte(input [31:0] word,input [7:0] shared_scale);
        integer exponent,unbiased,shift,rounded,remainder,half,code;
        reg [23:0] mantissa;
        begin
            exponent={1'b0,word[30:23]};
            mantissa={exponent!=0,word[22:0]};
            code=0;rounded=0;remainder=0;half=0;shift=0;unbiased=0;
            if(word[30:0]!=0)begin
                if(exponent==0)begin
                    exponent=1;
                    if(mantissa[23:8]==0)begin mantissa=mantissa<<16;exponent=exponent-16;end
                    if(mantissa[23:16]==0)begin mantissa=mantissa<<8;exponent=exponent-8;end
                    if(mantissa[23:20]==0)begin mantissa=mantissa<<4;exponent=exponent-4;end
                    if(mantissa[23:22]==0)begin mantissa=mantissa<<2;exponent=exponent-2;end
                    if(mantissa[23]==0)begin mantissa=mantissa<<1;exponent=exponent-1;end
                end
                unbiased=exponent-{1'b0,shared_scale};
                if(unbiased>=-6)begin
                    rounded=mantissa>>20;
                    remainder=mantissa[19:0];
                    if(remainder>20'h80000 || (remainder==20'h80000 && rounded[0]))rounded=rounded+1;
                    if(rounded==16)begin rounded=8;unbiased=unbiased+1;end
                    code=(unbiased+7)*8+rounded-8;
                end else begin
                    shift=14-unbiased;
                    if(shift<=24)begin
                        rounded=mantissa>>shift;
                        remainder=mantissa-(rounded<<shift);
                        half=1<<(shift-1);
                        if(remainder>half || (remainder==half && rounded[0]))rounded=rounded+1;
                        code=rounded;
                    end
                end
            end
            element_byte=code==0 ? 8'h80 : {word[31],code[6:0]};
        end
    endfunction
