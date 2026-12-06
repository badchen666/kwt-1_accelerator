// Latch-based clock-gate functional model. STA uses the actual platform cell.
module GENERIC_CLOCKGATE_RVT(output ECK,input E,SE,CK);
 reg enable_latched;
 always @(*)if(!CK)enable_latched=E|SE;
 assign ECK=CK & enable_latched;
endmodule
