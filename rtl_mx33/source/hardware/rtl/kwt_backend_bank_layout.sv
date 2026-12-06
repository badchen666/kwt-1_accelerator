// Eight-bank, 16-token backend candidate. Address selection only, no payload.
// Preconditions for FF1/FF2 workspace: V/WV/XQ drained and Q rows0..15 retired.
// C and Hq share row slots: C is released BEFORE that row's Hq is written.
// H FP32 rows0..3 use the existing four-row ring; rows4..15 use H_RAW below.
// FF2 stores the first 56 FP32 columns. Final 8 columns stay in existing LLMT
// result FIFOs while earlier columns feed the unchanged residual/LN2 path.
module kwt_backend_bank_layout(
 input [2:0] kind,input [7:0] index,input weight_64_blocks,
 output reg legal,output reg [2:0] bank,output reg [6:0] address
);
 localparam C_OR_HQ=0,H_RAW=1,G=2,Y_PARTIAL=3,WEIGHT=4;
 integer offset,entry;
 always @* begin
  legal=0;bank=0;address=0;offset=0;entry=0;
  case(kind)
   C_OR_HQ:begin
    legal=index<32;bank=index[2:0];address=7'd12+{5'b0,index[4:3]};
   end
   H_RAW:begin
    legal=index<96;bank=index[2:0];address={3'b0,index[6:3]};
   end
   G:begin
    legal=index<128;bank=index[2:0];
    address=index<112?7'd16+{3'b0,index[6:3]}:7'd126+{6'b0,index[3]};
   end
   Y_PARTIAL:begin
    legal=index<112;
    if(index<36)begin bank=3'(index/12);offset=int'(index)%12;end
    else begin entry=int'(index)-36;bank=3'd3+3'(entry/16);offset=entry%16;end
    if(offset<4)address=7'd12+7'(offset);
    else if(offset<12)address=7'd118+7'(offset-4);
    else if(offset<14)address=7'd50+7'(offset-12);
    else address=7'd76+7'(offset-14);
   end
   WEIGHT:begin
    legal=weight_64_blocks?index<64:index<128;
    bank=weight_64_blocks?index[5:3]:index[3:1];
    address=weight_64_blocks?7'd110+{4'b0,index[2:0]}:
     7'd110+{3'b0,index[6:4],1'b0}+{6'b0,index[0]};
   end
   default:;
  endcase
 end
endmodule
