`timescale 1ns/1ps
module sm99_exp(input signed [24:0] difference,output [24:0] value);
wire [24:0] a=-difference;
wire [42:0] aw={18'b0,a};
wire [42:0] scaled=43'd0 + (aw << 6) + (aw << 8) - (aw << 12) - (aw << 15) + (aw << 17);
wire [26:0] mag=scaled[42:16]+((scaled[15:0]>16'd32768)||((scaled[15:0]==16'd32768)&&scaled[16]));
wire signed [27:0] z=-$signed({1'b0,mag});
wire [4:0] sh=-($signed(z)>>>16);
wire [3:0] idx=z[15:12];
wire [29:0] fw={18'b0,z[11:0]};
reg [24:0] base;reg [29:0] t0,t1,t2,t3;
wire [29:0] prod=(t0+t1)+(t2+t3);
always @* begin base=0;t0=0;t1=0;t2=0;t3=0;case(idx)
4'd0:begin base=25'd16777216;t0=(fw << 12);t1=-(fw << 10);t2=-(fw << 8);t3=(fw << 6);end
4'd1:begin base=25'd17520007;t0=(fw << 12);t1=-(fw << 10);t2=-(fw << 6);t3=(fw << 4);end
4'd2:begin base=25'd18295684;t0=(fw << 12);t1=-(fw << 10);t2=(fw << 6);t3=(fw << 4);end
4'd3:begin base=25'd19105703;t0=(fw << 12);t1=-(fw << 10);t2=(fw << 8);t3=-(fw << 5);end
4'd4:begin base=25'd19951585;t0=(fw << 12);t1=-(fw << 9);t2=-(fw << 7);t3=-(fw << 3);end
4'd5:begin base=25'd20834917;t0=(fw << 12);t1=-(fw << 9);t2=(fw << 4);t3=(fw << 1);end
4'd6:begin base=25'd21757357;t0=(fw << 12);t1=-(fw << 8);t2=-(fw << 6);t3=-(fw << 4);end
4'd7:begin base=25'd22720638;t0=(fw << 12);t1=-(fw << 7);t2=-(fw << 5);t3=-(fw << 3);end
4'd8:begin base=25'd23726566;t0=(fw << 12);t1=(fw << 3);t2=-(fw << 0);t3=30'd0;end
4'd9:begin base=25'd24777031;t0=(fw << 12);t1=(fw << 8);t2=-(fw << 6);t3=-(fw << 2);end
4'd10:begin base=25'd25874004;t0=(fw << 12);t1=(fw << 9);t2=-(fw << 7);t3=-(fw << 3);end
4'd11:begin base=25'd27019544;t0=(fw << 12);t1=(fw << 9);t2=(fw << 6);t3=30'd0;end
4'd12:begin base=25'd28215802;t0=(fw << 12);t1=(fw << 10);t2=-(fw << 8);t3=(fw << 3);end
4'd13:begin base=25'd29465022;t0=(fw << 12);t1=(fw << 10);t2=-(fw << 5);t3=(fw << 2);end
4'd14:begin base=25'd30769550;t0=(fw << 12);t1=(fw << 10);t2=(fw << 8);t3=-(fw << 6);end
4'd15:begin base=25'd32131834;t0=(fw << 13);t1=-(fw << 11);t2=-(fw << 9);t3=-(fw << 7);end
endcase end
wire [25:0] raw={1'b0,base}+prod[29:4]+((prod[3:0]>4'd8)||((prod[3:0]==4'd8)&&prod[4]));
wire [50:0] shifted={raw,25'b0}>>sh;
assign value=(difference<=-25'sd1048576)?25'd0:shifted[49:25]+(shifted[24]&&((|shifted[23:0])||shifted[25]));
endmodule
