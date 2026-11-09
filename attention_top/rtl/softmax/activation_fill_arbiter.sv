// Three-way round-robin Activation Fill Arbiter for 528-bit Entries.
module activation_fill_arbiter (
    input wire clk,input wire rst_n,input wire active_bank,
    input wire dma_valid,output wire dma_ready,input wire dma_bank,input wire [6:0] dma_entry,
    input wire [511:0] dma_data,input wire [15:0] dma_scale,input wire dma_last,
    input wire pack_valid,output wire pack_ready,input wire pack_bank,input wire [6:0] pack_entry,
    input wire [511:0] pack_data,input wire [15:0] pack_scale,input wire pack_last,
    input wire softmax_valid,output wire softmax_ready,input wire softmax_bank,input wire [6:0] softmax_entry,
    input wire [511:0] softmax_data,input wire [15:0] softmax_scale,input wire softmax_last,
    output reg fill_valid,output reg fill_bank,output reg [6:0] fill_entry,
    output reg [511:0] fill_data,output reg [15:0] fill_scale,output reg fill_last,output reg active_bank_error
);
    reg [1:0] round_robin,selected;reg selected_valid,selected_bank,selected_last;
    reg [6:0] selected_entry;reg [511:0] selected_data;reg [15:0] selected_scale;
    always @*begin
        selected=0;selected_valid=0;
        case(round_robin)
            0:begin if(dma_valid)begin selected=0;selected_valid=1;end else if(pack_valid)begin selected=1;selected_valid=1;end else if(softmax_valid)begin selected=2;selected_valid=1;end end
            1:begin if(pack_valid)begin selected=1;selected_valid=1;end else if(softmax_valid)begin selected=2;selected_valid=1;end else if(dma_valid)begin selected=0;selected_valid=1;end end
            default:begin if(softmax_valid)begin selected=2;selected_valid=1;end else if(dma_valid)begin selected=0;selected_valid=1;end else if(pack_valid)begin selected=1;selected_valid=1;end end
        endcase
        selected_bank=0;selected_entry=0;selected_data=0;selected_scale=0;selected_last=0;
        case(selected)
            0:begin selected_bank=dma_bank;selected_entry=dma_entry;selected_data=dma_data;selected_scale=dma_scale;selected_last=dma_last;end
            1:begin selected_bank=pack_bank;selected_entry=pack_entry;selected_data=pack_data;selected_scale=pack_scale;selected_last=pack_last;end
            default:begin selected_bank=softmax_bank;selected_entry=softmax_entry;selected_data=softmax_data;selected_scale=softmax_scale;selected_last=softmax_last;end
        endcase
        fill_valid=selected_valid;fill_bank=selected_bank;fill_entry=selected_entry;fill_data=selected_data;fill_scale=selected_scale;fill_last=selected_last;
        if(selected_valid&&selected==2&&selected_bank==active_bank)fill_valid=0;
    end
    assign dma_ready=fill_valid&&selected==0;assign pack_ready=fill_valid&&selected==1;assign softmax_ready=fill_valid&&selected==2;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin round_robin<=0;active_bank_error<=0;end
        else begin
            if(selected_valid&&selected==2&&selected_bank==active_bank)active_bank_error<=1;
            if(fill_valid)round_robin<=selected==2?0:selected+1'b1;
        end
    end
endmodule
