// Fixed combinational address decode. No state, payload, tags or cache.
// Exhaustively identical to source SHA256 e2376ac8db412e29b17fdff82aa4dda8b158917f86638fb9a8ad65d6343d8053 for all3040 inputs.
function automatic [2:0] dm_x_bank(input [7:0] i);
 case(i)
  8'd0,8'd3,8'd6,8'd9,8'd12,8'd15,8'd18,8'd21,8'd24,8'd27,8'd30,8'd33,8'd36,8'd39,8'd42,8'd45,8'd48,8'd51,8'd54,8'd57,8'd60,8'd63,8'd66,8'd69,8'd72,8'd75,8'd78,8'd81,8'd84,8'd87,8'd90,8'd93,8'd96,8'd99,8'd102,8'd105,8'd108,8'd111,8'd114,8'd117,8'd120,8'd123,8'd126,8'd129,8'd132,8'd135,8'd138,8'd141,8'd144,8'd147,8'd150,8'd153,8'd156,8'd159,8'd162,8'd165,8'd168,8'd171,8'd174,8'd177,8'd180,8'd183,8'd186,8'd189,8'd192,8'd195,8'd198,8'd201,8'd204,8'd207,8'd210,8'd213,8'd216,8'd219,8'd222,8'd225,8'd228,8'd231,8'd234,8'd237,8'd240,8'd243,8'd246,8'd249,8'd252,8'd255: dm_x_bank=3'd1;
  8'd1,8'd4,8'd7,8'd10,8'd13,8'd16,8'd19,8'd22,8'd25,8'd28,8'd31,8'd34,8'd37,8'd40,8'd43,8'd46,8'd49,8'd52,8'd55,8'd58,8'd61,8'd64,8'd67,8'd70,8'd73,8'd76,8'd79,8'd82,8'd85,8'd88,8'd91,8'd94,8'd97,8'd100,8'd103,8'd106,8'd109,8'd112,8'd115,8'd118,8'd121,8'd124,8'd127,8'd130,8'd133,8'd136,8'd139,8'd142,8'd145,8'd148,8'd151,8'd154,8'd157,8'd160,8'd163,8'd166,8'd169,8'd172,8'd175,8'd178,8'd181,8'd184,8'd187,8'd190,8'd193,8'd196,8'd199,8'd202,8'd205,8'd208,8'd211,8'd214,8'd217,8'd220,8'd223,8'd226,8'd229,8'd232,8'd235,8'd238,8'd241,8'd244,8'd247,8'd250,8'd253: dm_x_bank=3'd2;
  8'd2,8'd5,8'd8,8'd11,8'd14,8'd17,8'd20,8'd23,8'd26,8'd29,8'd32,8'd35,8'd38,8'd41,8'd44,8'd47,8'd50,8'd53,8'd56,8'd59,8'd62,8'd65,8'd68,8'd71,8'd74,8'd77,8'd80,8'd83,8'd86,8'd89,8'd92,8'd95,8'd98,8'd101,8'd104,8'd107,8'd110,8'd113,8'd116,8'd119,8'd122,8'd125,8'd128,8'd131,8'd134,8'd137,8'd140,8'd143,8'd146,8'd149,8'd152,8'd155,8'd158,8'd161,8'd164,8'd167,8'd170,8'd173,8'd176,8'd179,8'd182,8'd185,8'd188,8'd191,8'd194,8'd197,8'd200,8'd203,8'd206,8'd209,8'd212,8'd215,8'd218,8'd221,8'd224,8'd227,8'd230,8'd233,8'd236,8'd239,8'd242,8'd245,8'd248,8'd251,8'd254: dm_x_bank=3'd3;
  default: dm_x_bank='0;
 endcase
endfunction

function automatic [6:0] dm_x_addr(input [7:0] i);
 case(i)
  8'd0,8'd1,8'd2: dm_x_addr=7'd0;
  8'd3,8'd4,8'd5: dm_x_addr=7'd1;
  8'd6,8'd7,8'd8: dm_x_addr=7'd2;
  8'd9,8'd10,8'd11: dm_x_addr=7'd3;
  8'd12,8'd13,8'd14: dm_x_addr=7'd4;
  8'd15,8'd16,8'd17: dm_x_addr=7'd5;
  8'd18,8'd19,8'd20: dm_x_addr=7'd6;
  8'd21,8'd22,8'd23: dm_x_addr=7'd7;
  8'd24,8'd25,8'd26: dm_x_addr=7'd8;
  8'd27,8'd28,8'd29: dm_x_addr=7'd9;
  8'd30,8'd31,8'd32: dm_x_addr=7'd10;
  8'd33,8'd34,8'd35: dm_x_addr=7'd11;
  8'd36,8'd37,8'd38: dm_x_addr=7'd12;
  8'd39,8'd40,8'd41: dm_x_addr=7'd13;
  8'd42,8'd43,8'd44: dm_x_addr=7'd14;
  8'd45,8'd46,8'd47: dm_x_addr=7'd15;
  8'd48,8'd49,8'd50: dm_x_addr=7'd16;
  8'd51,8'd52,8'd53: dm_x_addr=7'd17;
  8'd54,8'd55,8'd56: dm_x_addr=7'd18;
  8'd57,8'd58,8'd59: dm_x_addr=7'd19;
  8'd60,8'd61,8'd62: dm_x_addr=7'd20;
  8'd63,8'd64,8'd65: dm_x_addr=7'd21;
  8'd66,8'd67,8'd68: dm_x_addr=7'd22;
  8'd69,8'd70,8'd71: dm_x_addr=7'd23;
  8'd72,8'd73,8'd74: dm_x_addr=7'd24;
  8'd75,8'd76,8'd77: dm_x_addr=7'd25;
  8'd78,8'd79,8'd80: dm_x_addr=7'd26;
  8'd81,8'd82,8'd83: dm_x_addr=7'd27;
  8'd84,8'd85,8'd86: dm_x_addr=7'd28;
  8'd87,8'd88,8'd89: dm_x_addr=7'd29;
  8'd90,8'd91,8'd92: dm_x_addr=7'd30;
  8'd93,8'd94,8'd95: dm_x_addr=7'd31;
  8'd96,8'd97,8'd98: dm_x_addr=7'd32;
  8'd99,8'd100,8'd101: dm_x_addr=7'd33;
  8'd102,8'd103,8'd104: dm_x_addr=7'd34;
  8'd105,8'd106,8'd107: dm_x_addr=7'd35;
  8'd108,8'd109,8'd110: dm_x_addr=7'd36;
  8'd111,8'd112,8'd113: dm_x_addr=7'd37;
  8'd114,8'd115,8'd116: dm_x_addr=7'd38;
  8'd117,8'd118,8'd119: dm_x_addr=7'd39;
  8'd120,8'd121,8'd122: dm_x_addr=7'd40;
  8'd123,8'd124,8'd125: dm_x_addr=7'd41;
  8'd126,8'd127,8'd128: dm_x_addr=7'd42;
  8'd129,8'd130,8'd131: dm_x_addr=7'd43;
  8'd132,8'd133,8'd134: dm_x_addr=7'd44;
  8'd135,8'd136,8'd137: dm_x_addr=7'd45;
  8'd138,8'd139,8'd140: dm_x_addr=7'd46;
  8'd141,8'd142,8'd143: dm_x_addr=7'd47;
  8'd144,8'd145,8'd146: dm_x_addr=7'd48;
  8'd147,8'd148,8'd149: dm_x_addr=7'd49;
  8'd150,8'd151,8'd152: dm_x_addr=7'd50;
  8'd153,8'd154,8'd155: dm_x_addr=7'd51;
  8'd156,8'd157,8'd158: dm_x_addr=7'd52;
  8'd159,8'd160,8'd161: dm_x_addr=7'd53;
  8'd162,8'd163,8'd164: dm_x_addr=7'd54;
  8'd165,8'd166,8'd167: dm_x_addr=7'd55;
  8'd168,8'd169,8'd170: dm_x_addr=7'd56;
  8'd171,8'd172,8'd173: dm_x_addr=7'd57;
  8'd174,8'd175,8'd176: dm_x_addr=7'd58;
  8'd177,8'd178,8'd179: dm_x_addr=7'd59;
  8'd180,8'd181,8'd182: dm_x_addr=7'd60;
  8'd183,8'd184,8'd185: dm_x_addr=7'd61;
  8'd186,8'd187,8'd188: dm_x_addr=7'd62;
  8'd189,8'd190,8'd191: dm_x_addr=7'd63;
  8'd192,8'd193,8'd194: dm_x_addr=7'd64;
  8'd195,8'd196,8'd197: dm_x_addr=7'd65;
  8'd198,8'd199,8'd200: dm_x_addr=7'd66;
  8'd201,8'd202,8'd203: dm_x_addr=7'd67;
  8'd204,8'd205,8'd206: dm_x_addr=7'd68;
  8'd207,8'd208,8'd209: dm_x_addr=7'd69;
  8'd210,8'd211,8'd212: dm_x_addr=7'd70;
  8'd213,8'd214,8'd215: dm_x_addr=7'd71;
  8'd216,8'd217,8'd218: dm_x_addr=7'd72;
  8'd219,8'd220,8'd221: dm_x_addr=7'd73;
  8'd222,8'd223,8'd224: dm_x_addr=7'd74;
  8'd225,8'd226,8'd227: dm_x_addr=7'd75;
  8'd228,8'd229,8'd230: dm_x_addr=7'd76;
  8'd231,8'd232,8'd233: dm_x_addr=7'd77;
  8'd234,8'd235,8'd236: dm_x_addr=7'd78;
  8'd237,8'd238,8'd239: dm_x_addr=7'd79;
  8'd240,8'd241,8'd242: dm_x_addr=7'd80;
  8'd243,8'd244,8'd245: dm_x_addr=7'd81;
  8'd246,8'd247,8'd248: dm_x_addr=7'd82;
  8'd249,8'd250,8'd251: dm_x_addr=7'd83;
  8'd252,8'd253,8'd254: dm_x_addr=7'd84;
  8'd255: dm_x_addr=7'd85;
  default: dm_x_addr='0;
 endcase
endfunction

function automatic [2:0] dm_q_bank(input [7:0] i);
 case(i)
  8'd0,8'd5,8'd10,8'd15,8'd20,8'd25,8'd30,8'd35,8'd40,8'd45,8'd50,8'd55,8'd60,8'd65,8'd70,8'd75,8'd80,8'd85,8'd90,8'd95,8'd100,8'd105,8'd110,8'd115,8'd120,8'd125,8'd130,8'd135,8'd140,8'd145,8'd150,8'd155,8'd160,8'd165,8'd170,8'd175,8'd180,8'd185,8'd190,8'd195,8'd200,8'd205,8'd210,8'd215,8'd220,8'd225,8'd230,8'd235,8'd240,8'd245,8'd250,8'd255: dm_q_bank=3'd0;
  8'd1,8'd6,8'd11,8'd16,8'd21,8'd26,8'd31,8'd36,8'd41,8'd46,8'd51,8'd56,8'd61,8'd66,8'd71,8'd76,8'd81,8'd86,8'd91,8'd96,8'd101,8'd106,8'd111,8'd116,8'd121,8'd126,8'd131,8'd136,8'd141,8'd146,8'd151,8'd156,8'd161,8'd166,8'd171,8'd176,8'd181,8'd186,8'd191,8'd196,8'd201,8'd206,8'd211,8'd216,8'd221,8'd226,8'd231,8'd236,8'd241,8'd246,8'd251: dm_q_bank=3'd4;
  8'd2,8'd7,8'd12,8'd17,8'd22,8'd27,8'd32,8'd37,8'd42,8'd47,8'd52,8'd57,8'd62,8'd67,8'd72,8'd77,8'd82,8'd87,8'd92,8'd97,8'd102,8'd107,8'd112,8'd117,8'd122,8'd127,8'd132,8'd137,8'd142,8'd147,8'd152,8'd157,8'd162,8'd167,8'd172,8'd177,8'd182,8'd187,8'd192,8'd197,8'd202,8'd207,8'd212,8'd217,8'd222,8'd227,8'd232,8'd237,8'd242,8'd247,8'd252: dm_q_bank=3'd5;
  8'd3,8'd8,8'd13,8'd18,8'd23,8'd28,8'd33,8'd38,8'd43,8'd48,8'd53,8'd58,8'd63,8'd68,8'd73,8'd78,8'd83,8'd88,8'd93,8'd98,8'd103,8'd108,8'd113,8'd118,8'd123,8'd128,8'd133,8'd138,8'd143,8'd148,8'd153,8'd158,8'd163,8'd168,8'd173,8'd178,8'd183,8'd188,8'd193,8'd198,8'd203,8'd208,8'd213,8'd218,8'd223,8'd228,8'd233,8'd238,8'd243,8'd248,8'd253: dm_q_bank=3'd6;
  8'd4,8'd9,8'd14,8'd19,8'd24,8'd29,8'd34,8'd39,8'd44,8'd49,8'd54,8'd59,8'd64,8'd69,8'd74,8'd79,8'd84,8'd89,8'd94,8'd99,8'd104,8'd109,8'd114,8'd119,8'd124,8'd129,8'd134,8'd139,8'd144,8'd149,8'd154,8'd159,8'd164,8'd169,8'd174,8'd179,8'd184,8'd189,8'd194,8'd199,8'd204,8'd209,8'd214,8'd219,8'd224,8'd229,8'd234,8'd239,8'd244,8'd249,8'd254: dm_q_bank=3'd7;
  default: dm_q_bank='0;
 endcase
endfunction

function automatic [2:0] dm_hq16_bank(input [3:0] slot,input half);
 case({slot,half})
  5'd0,5'd1,5'd2,5'd3,5'd4,5'd5,5'd6,5'd7,5'd8,5'd9,5'd10,5'd11,5'd12,5'd13,5'd14,5'd15,5'd27,5'd30: dm_hq16_bank=3'd1;
  5'd28,5'd31: dm_hq16_bank=3'd2;
  5'd16,5'd17,5'd18,5'd19,5'd20,5'd21,5'd22,5'd23,5'd24,5'd25,5'd26,5'd29: dm_hq16_bank=3'd3;
  default: dm_hq16_bank='0;
 endcase
endfunction

function automatic [6:0] dm_hq16_addr(input [3:0] slot,input half);
 case({slot,half})
  5'd26: dm_hq16_addr=7'd10;
  5'd27,5'd28,5'd29: dm_hq16_addr=7'd11;
  5'd30,5'd31: dm_hq16_addr=7'd12;
  5'd0: dm_hq16_addr=7'd110;
  5'd1: dm_hq16_addr=7'd111;
  5'd2: dm_hq16_addr=7'd112;
  5'd3: dm_hq16_addr=7'd113;
  5'd4: dm_hq16_addr=7'd114;
  5'd5: dm_hq16_addr=7'd115;
  5'd6: dm_hq16_addr=7'd116;
  5'd7: dm_hq16_addr=7'd117;
  5'd8,5'd16: dm_hq16_addr=7'd118;
  5'd9,5'd17: dm_hq16_addr=7'd119;
  5'd10,5'd18: dm_hq16_addr=7'd120;
  5'd11,5'd19: dm_hq16_addr=7'd121;
  5'd12,5'd20: dm_hq16_addr=7'd122;
  5'd13,5'd21: dm_hq16_addr=7'd123;
  5'd14,5'd22: dm_hq16_addr=7'd124;
  5'd15,5'd23: dm_hq16_addr=7'd125;
  5'd24: dm_hq16_addr=7'd126;
  5'd25: dm_hq16_addr=7'd127;
  default: dm_hq16_addr='0;
 endcase
endfunction

function automatic [7:0] dm_g_hq16_index(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd32: dm_g_hq16_index=8'd0;
  7'd33: dm_g_hq16_index=8'd1;
  7'd34: dm_g_hq16_index=8'd2;
  7'd35: dm_g_hq16_index=8'd3;
  7'd36: dm_g_hq16_index=8'd4;
  7'd37: dm_g_hq16_index=8'd5;
  7'd38: dm_g_hq16_index=8'd6;
  7'd39: dm_g_hq16_index=8'd7;
  7'd40: dm_g_hq16_index=8'd8;
  7'd41: dm_g_hq16_index=8'd9;
  7'd42: dm_g_hq16_index=8'd10;
  7'd43: dm_g_hq16_index=8'd11;
  7'd44: dm_g_hq16_index=8'd12;
  7'd45: dm_g_hq16_index=8'd13;
  7'd46: dm_g_hq16_index=8'd14;
  7'd47: dm_g_hq16_index=8'd15;
  7'd48: dm_g_hq16_index=8'd16;
  7'd49: dm_g_hq16_index=8'd17;
  7'd50: dm_g_hq16_index=8'd18;
  7'd51: dm_g_hq16_index=8'd19;
  7'd52: dm_g_hq16_index=8'd20;
  7'd53: dm_g_hq16_index=8'd21;
  7'd54: dm_g_hq16_index=8'd22;
  7'd55: dm_g_hq16_index=8'd23;
  7'd56: dm_g_hq16_index=8'd24;
  7'd57: dm_g_hq16_index=8'd25;
  7'd58: dm_g_hq16_index=8'd26;
  7'd59: dm_g_hq16_index=8'd27;
  7'd60: dm_g_hq16_index=8'd28;
  7'd61: dm_g_hq16_index=8'd29;
  7'd62: dm_g_hq16_index=8'd30;
  7'd63: dm_g_hq16_index=8'd31;
  7'd64: dm_g_hq16_index=8'd38;
  7'd65: dm_g_hq16_index=8'd39;
  7'd66: dm_g_hq16_index=8'd40;
  7'd67: dm_g_hq16_index=8'd41;
  7'd68: dm_g_hq16_index=8'd42;
  7'd69: dm_g_hq16_index=8'd43;
  7'd70: dm_g_hq16_index=8'd44;
  7'd71: dm_g_hq16_index=8'd45;
  7'd72: dm_g_hq16_index=8'd46;
  7'd73: dm_g_hq16_index=8'd47;
  7'd74: dm_g_hq16_index=8'd48;
  7'd75: dm_g_hq16_index=8'd49;
  7'd76: dm_g_hq16_index=8'd50;
  7'd77: dm_g_hq16_index=8'd51;
  7'd78: dm_g_hq16_index=8'd52;
  7'd79: dm_g_hq16_index=8'd53;
  7'd80: dm_g_hq16_index=8'd54;
  7'd81: dm_g_hq16_index=8'd55;
  7'd82: dm_g_hq16_index=8'd56;
  7'd83: dm_g_hq16_index=8'd57;
  7'd84: dm_g_hq16_index=8'd58;
  7'd85: dm_g_hq16_index=8'd59;
  7'd86: dm_g_hq16_index=8'd60;
  7'd87: dm_g_hq16_index=8'd61;
  7'd88: dm_g_hq16_index=8'd62;
  7'd89: dm_g_hq16_index=8'd63;
  7'd90: dm_g_hq16_index=8'd64;
  7'd91: dm_g_hq16_index=8'd65;
  7'd92: dm_g_hq16_index=8'd66;
  7'd93: dm_g_hq16_index=8'd67;
  7'd94: dm_g_hq16_index=8'd68;
  7'd95: dm_g_hq16_index=8'd69;
  7'd96: dm_g_hq16_index=8'd70;
  7'd97: dm_g_hq16_index=8'd71;
  7'd98: dm_g_hq16_index=8'd72;
  7'd99: dm_g_hq16_index=8'd73;
  7'd100: dm_g_hq16_index=8'd74;
  7'd101: dm_g_hq16_index=8'd75;
  7'd102: dm_g_hq16_index=8'd76;
  7'd103: dm_g_hq16_index=8'd77;
  7'd104: dm_g_hq16_index=8'd78;
  7'd105: dm_g_hq16_index=8'd79;
  7'd106: dm_g_hq16_index=8'd80;
  7'd107: dm_g_hq16_index=8'd81;
  7'd108: dm_g_hq16_index=8'd82;
  7'd109: dm_g_hq16_index=8'd83;
  7'd110: dm_g_hq16_index=8'd84;
  7'd111: dm_g_hq16_index=8'd85;
  7'd112: dm_g_hq16_index=8'd86;
  7'd113: dm_g_hq16_index=8'd87;
  7'd114: dm_g_hq16_index=8'd88;
  7'd115: dm_g_hq16_index=8'd89;
  7'd116: dm_g_hq16_index=8'd90;
  7'd117: dm_g_hq16_index=8'd91;
  7'd118: dm_g_hq16_index=8'd92;
  7'd119: dm_g_hq16_index=8'd93;
  7'd120: dm_g_hq16_index=8'd94;
  7'd121: dm_g_hq16_index=8'd95;
  7'd122: dm_g_hq16_index=8'd96;
  7'd123: dm_g_hq16_index=8'd97;
  7'd124: dm_g_hq16_index=8'd98;
  7'd125: dm_g_hq16_index=8'd99;
  7'd126: dm_g_hq16_index=8'd100;
  7'd127: dm_g_hq16_index=8'd101;
  7'd0: dm_g_hq16_index=8'd224;
  7'd1: dm_g_hq16_index=8'd225;
  7'd2: dm_g_hq16_index=8'd226;
  7'd3: dm_g_hq16_index=8'd227;
  7'd4: dm_g_hq16_index=8'd228;
  7'd5: dm_g_hq16_index=8'd229;
  7'd6: dm_g_hq16_index=8'd230;
  7'd7: dm_g_hq16_index=8'd231;
  7'd8: dm_g_hq16_index=8'd232;
  7'd9: dm_g_hq16_index=8'd233;
  7'd10: dm_g_hq16_index=8'd234;
  7'd11: dm_g_hq16_index=8'd235;
  7'd12: dm_g_hq16_index=8'd236;
  7'd13: dm_g_hq16_index=8'd237;
  7'd14: dm_g_hq16_index=8'd238;
  7'd15: dm_g_hq16_index=8'd239;
  7'd16: dm_g_hq16_index=8'd240;
  7'd17: dm_g_hq16_index=8'd241;
  7'd18: dm_g_hq16_index=8'd242;
  7'd19: dm_g_hq16_index=8'd243;
  7'd20: dm_g_hq16_index=8'd244;
  7'd21: dm_g_hq16_index=8'd245;
  7'd22: dm_g_hq16_index=8'd246;
  7'd23: dm_g_hq16_index=8'd247;
  7'd24: dm_g_hq16_index=8'd248;
  7'd25: dm_g_hq16_index=8'd249;
  7'd26: dm_g_hq16_index=8'd250;
  7'd27: dm_g_hq16_index=8'd251;
  7'd28: dm_g_hq16_index=8'd252;
  7'd29: dm_g_hq16_index=8'd253;
  7'd30: dm_g_hq16_index=8'd254;
  7'd31: dm_g_hq16_index=8'd255;
  default: dm_g_hq16_index='0;
 endcase
endfunction

function automatic [2:0] dm_g_hq16_bank(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd0,7'd1,7'd32,7'd35,7'd38,7'd41,7'd44,7'd47,7'd50,7'd53,7'd56,7'd59,7'd62,7'd65,7'd68,7'd71,7'd74,7'd77,7'd80,7'd83,7'd86,7'd89,7'd92,7'd95,7'd98,7'd101,7'd104,7'd107,7'd110,7'd113,7'd116,7'd119,7'd122,7'd125: dm_g_hq16_bank=3'd1;
  7'd2,7'd3,7'd4,7'd5,7'd6,7'd7,7'd8,7'd9,7'd10,7'd11,7'd12,7'd13,7'd14,7'd15,7'd16,7'd17,7'd18,7'd19,7'd20,7'd21,7'd33,7'd36,7'd39,7'd42,7'd45,7'd48,7'd51,7'd54,7'd57,7'd60,7'd63,7'd66,7'd69,7'd72,7'd75,7'd78,7'd81,7'd84,7'd87,7'd90,7'd93,7'd96,7'd99,7'd102,7'd105,7'd108,7'd111,7'd114,7'd117,7'd120,7'd123,7'd126: dm_g_hq16_bank=3'd2;
  7'd22,7'd23,7'd24,7'd25,7'd26,7'd27,7'd28,7'd29,7'd30,7'd31,7'd34,7'd37,7'd40,7'd43,7'd46,7'd49,7'd52,7'd55,7'd58,7'd61,7'd64,7'd67,7'd70,7'd73,7'd76,7'd79,7'd82,7'd85,7'd88,7'd91,7'd94,7'd97,7'd100,7'd103,7'd106,7'd109,7'd112,7'd115,7'd118,7'd121,7'd124,7'd127: dm_g_hq16_bank=3'd3;
  default: dm_g_hq16_bank='0;
 endcase
endfunction

function automatic [6:0] dm_g_hq16_addr(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd32,7'd33,7'd34: dm_g_hq16_addr=7'd0;
  7'd35,7'd36,7'd37: dm_g_hq16_addr=7'd1;
  7'd38,7'd39,7'd40: dm_g_hq16_addr=7'd2;
  7'd41,7'd42,7'd43: dm_g_hq16_addr=7'd3;
  7'd44,7'd45,7'd46: dm_g_hq16_addr=7'd4;
  7'd47,7'd48,7'd49: dm_g_hq16_addr=7'd5;
  7'd50,7'd51,7'd52: dm_g_hq16_addr=7'd6;
  7'd53,7'd54,7'd55: dm_g_hq16_addr=7'd7;
  7'd56,7'd57,7'd58: dm_g_hq16_addr=7'd8;
  7'd59,7'd60,7'd61: dm_g_hq16_addr=7'd9;
  7'd62,7'd63: dm_g_hq16_addr=7'd10;
  7'd64: dm_g_hq16_addr=7'd12;
  7'd65,7'd66,7'd67: dm_g_hq16_addr=7'd13;
  7'd68,7'd69,7'd70: dm_g_hq16_addr=7'd14;
  7'd71,7'd72,7'd73: dm_g_hq16_addr=7'd15;
  7'd74,7'd75,7'd76: dm_g_hq16_addr=7'd16;
  7'd77,7'd78,7'd79: dm_g_hq16_addr=7'd17;
  7'd80,7'd81,7'd82: dm_g_hq16_addr=7'd18;
  7'd83,7'd84,7'd85: dm_g_hq16_addr=7'd19;
  7'd86,7'd87,7'd88: dm_g_hq16_addr=7'd20;
  7'd89,7'd90,7'd91: dm_g_hq16_addr=7'd21;
  7'd92,7'd93,7'd94: dm_g_hq16_addr=7'd22;
  7'd95,7'd96,7'd97: dm_g_hq16_addr=7'd23;
  7'd98,7'd99,7'd100: dm_g_hq16_addr=7'd24;
  7'd101,7'd102,7'd103: dm_g_hq16_addr=7'd25;
  7'd104,7'd105,7'd106: dm_g_hq16_addr=7'd26;
  7'd107,7'd108,7'd109: dm_g_hq16_addr=7'd27;
  7'd110,7'd111,7'd112: dm_g_hq16_addr=7'd28;
  7'd113,7'd114,7'd115: dm_g_hq16_addr=7'd29;
  7'd116,7'd117,7'd118: dm_g_hq16_addr=7'd30;
  7'd119,7'd120,7'd121: dm_g_hq16_addr=7'd31;
  7'd122,7'd123,7'd124: dm_g_hq16_addr=7'd32;
  7'd125,7'd126,7'd127: dm_g_hq16_addr=7'd33;
  7'd2,7'd22: dm_g_hq16_addr=7'd108;
  7'd3,7'd23: dm_g_hq16_addr=7'd109;
  7'd4,7'd24: dm_g_hq16_addr=7'd110;
  7'd5,7'd25: dm_g_hq16_addr=7'd111;
  7'd6,7'd26: dm_g_hq16_addr=7'd112;
  7'd7,7'd27: dm_g_hq16_addr=7'd113;
  7'd8,7'd28: dm_g_hq16_addr=7'd114;
  7'd9,7'd29: dm_g_hq16_addr=7'd115;
  7'd10,7'd30: dm_g_hq16_addr=7'd116;
  7'd11,7'd31: dm_g_hq16_addr=7'd117;
  7'd12: dm_g_hq16_addr=7'd118;
  7'd13: dm_g_hq16_addr=7'd119;
  7'd14: dm_g_hq16_addr=7'd120;
  7'd15: dm_g_hq16_addr=7'd121;
  7'd16: dm_g_hq16_addr=7'd122;
  7'd17: dm_g_hq16_addr=7'd123;
  7'd18: dm_g_hq16_addr=7'd124;
  7'd19: dm_g_hq16_addr=7'd125;
  7'd0,7'd20: dm_g_hq16_addr=7'd126;
  7'd1,7'd21: dm_g_hq16_addr=7'd127;
  default: dm_g_hq16_addr='0;
 endcase
endfunction

function automatic [6:0] dm_g_hq16_retired(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd0,7'd1,7'd2,7'd3,7'd4,7'd5,7'd6,7'd7,7'd8,7'd9,7'd10,7'd11,7'd12,7'd13,7'd14,7'd15,7'd16,7'd17,7'd18,7'd19,7'd20,7'd21,7'd22,7'd23,7'd24,7'd25,7'd26,7'd27,7'd28,7'd29,7'd30,7'd31: dm_g_hq16_retired=7'd0;
  7'd32,7'd33: dm_g_hq16_retired=7'd7;
  7'd34,7'd35: dm_g_hq16_retired=7'd8;
  7'd36,7'd37: dm_g_hq16_retired=7'd9;
  7'd38,7'd39: dm_g_hq16_retired=7'd10;
  7'd40,7'd41: dm_g_hq16_retired=7'd11;
  7'd42,7'd43: dm_g_hq16_retired=7'd12;
  7'd44,7'd45: dm_g_hq16_retired=7'd13;
  7'd46,7'd47: dm_g_hq16_retired=7'd14;
  7'd48,7'd49: dm_g_hq16_retired=7'd15;
  7'd50,7'd51: dm_g_hq16_retired=7'd16;
  7'd52,7'd53: dm_g_hq16_retired=7'd17;
  7'd54,7'd55: dm_g_hq16_retired=7'd18;
  7'd56,7'd57: dm_g_hq16_retired=7'd19;
  7'd58,7'd59: dm_g_hq16_retired=7'd20;
  7'd60,7'd61: dm_g_hq16_retired=7'd21;
  7'd62,7'd63: dm_g_hq16_retired=7'd22;
  7'd64,7'd65: dm_g_hq16_retired=7'd26;
  7'd66,7'd67: dm_g_hq16_retired=7'd27;
  7'd68,7'd69: dm_g_hq16_retired=7'd28;
  7'd70,7'd71: dm_g_hq16_retired=7'd29;
  7'd72,7'd73: dm_g_hq16_retired=7'd30;
  7'd74,7'd75: dm_g_hq16_retired=7'd31;
  7'd76,7'd77: dm_g_hq16_retired=7'd32;
  7'd78,7'd79: dm_g_hq16_retired=7'd33;
  7'd80,7'd81: dm_g_hq16_retired=7'd34;
  7'd82,7'd83: dm_g_hq16_retired=7'd35;
  7'd84,7'd85: dm_g_hq16_retired=7'd36;
  7'd86,7'd87: dm_g_hq16_retired=7'd37;
  7'd88,7'd89: dm_g_hq16_retired=7'd38;
  7'd90,7'd91: dm_g_hq16_retired=7'd39;
  7'd92,7'd93: dm_g_hq16_retired=7'd40;
  7'd94,7'd95: dm_g_hq16_retired=7'd41;
  7'd96,7'd97: dm_g_hq16_retired=7'd42;
  7'd98,7'd99: dm_g_hq16_retired=7'd43;
  7'd100,7'd101: dm_g_hq16_retired=7'd44;
  7'd102,7'd103: dm_g_hq16_retired=7'd45;
  7'd104,7'd105: dm_g_hq16_retired=7'd46;
  7'd106,7'd107: dm_g_hq16_retired=7'd47;
  7'd108,7'd109: dm_g_hq16_retired=7'd48;
  7'd110,7'd111: dm_g_hq16_retired=7'd49;
  7'd112,7'd113: dm_g_hq16_retired=7'd50;
  7'd114,7'd115: dm_g_hq16_retired=7'd51;
  7'd116,7'd117: dm_g_hq16_retired=7'd52;
  7'd118,7'd119: dm_g_hq16_retired=7'd53;
  7'd120,7'd121: dm_g_hq16_retired=7'd54;
  7'd122,7'd123: dm_g_hq16_retired=7'd55;
  7'd124,7'd125: dm_g_hq16_retired=7'd56;
  7'd126,7'd127: dm_g_hq16_retired=7'd57;
  default: dm_g_hq16_retired='0;
 endcase
endfunction

function automatic [6:0] dm_q_addr(input [7:0] i);
 case(i)
  8'd0,8'd1,8'd2,8'd3,8'd4: dm_q_addr=7'd0;
  8'd5,8'd6,8'd7,8'd8,8'd9: dm_q_addr=7'd1;
  8'd10,8'd11,8'd12,8'd13,8'd14: dm_q_addr=7'd2;
  8'd15,8'd16,8'd17,8'd18,8'd19: dm_q_addr=7'd3;
  8'd20,8'd21,8'd22,8'd23,8'd24: dm_q_addr=7'd4;
  8'd25,8'd26,8'd27,8'd28,8'd29: dm_q_addr=7'd5;
  8'd30,8'd31,8'd32,8'd33,8'd34: dm_q_addr=7'd6;
  8'd35,8'd36,8'd37,8'd38,8'd39: dm_q_addr=7'd7;
  8'd40,8'd41,8'd42,8'd43,8'd44: dm_q_addr=7'd8;
  8'd45,8'd46,8'd47,8'd48,8'd49: dm_q_addr=7'd9;
  8'd50,8'd51,8'd52,8'd53,8'd54: dm_q_addr=7'd10;
  8'd55,8'd56,8'd57,8'd58,8'd59: dm_q_addr=7'd11;
  8'd60,8'd61,8'd62,8'd63,8'd64: dm_q_addr=7'd12;
  8'd65,8'd66,8'd67,8'd68,8'd69: dm_q_addr=7'd13;
  8'd70,8'd71,8'd72,8'd73,8'd74: dm_q_addr=7'd14;
  8'd75,8'd76,8'd77,8'd78,8'd79: dm_q_addr=7'd15;
  8'd80,8'd81,8'd82,8'd83,8'd84: dm_q_addr=7'd16;
  8'd85,8'd86,8'd87,8'd88,8'd89: dm_q_addr=7'd17;
  8'd90,8'd91,8'd92,8'd93,8'd94: dm_q_addr=7'd18;
  8'd95,8'd96,8'd97,8'd98,8'd99: dm_q_addr=7'd19;
  8'd100,8'd101,8'd102,8'd103,8'd104: dm_q_addr=7'd20;
  8'd105,8'd106,8'd107,8'd108,8'd109: dm_q_addr=7'd21;
  8'd110,8'd111,8'd112,8'd113,8'd114: dm_q_addr=7'd22;
  8'd115,8'd116,8'd117,8'd118,8'd119: dm_q_addr=7'd23;
  8'd120,8'd121,8'd122,8'd123,8'd124: dm_q_addr=7'd24;
  8'd125,8'd126,8'd127,8'd128,8'd129: dm_q_addr=7'd25;
  8'd130,8'd131,8'd132,8'd133,8'd134: dm_q_addr=7'd26;
  8'd135,8'd136,8'd137,8'd138,8'd139: dm_q_addr=7'd27;
  8'd140,8'd141,8'd142,8'd143,8'd144: dm_q_addr=7'd28;
  8'd145,8'd146,8'd147,8'd148,8'd149: dm_q_addr=7'd29;
  8'd150,8'd151,8'd152,8'd153,8'd154: dm_q_addr=7'd30;
  8'd155,8'd156,8'd157,8'd158,8'd159: dm_q_addr=7'd31;
  8'd160,8'd161,8'd162,8'd163,8'd164: dm_q_addr=7'd32;
  8'd165,8'd166,8'd167,8'd168,8'd169: dm_q_addr=7'd33;
  8'd170,8'd171,8'd172,8'd173,8'd174: dm_q_addr=7'd34;
  8'd175,8'd176,8'd177,8'd178,8'd179: dm_q_addr=7'd35;
  8'd180,8'd181,8'd182,8'd183,8'd184: dm_q_addr=7'd36;
  8'd185,8'd186,8'd187,8'd188,8'd189: dm_q_addr=7'd37;
  8'd190,8'd191,8'd192,8'd193,8'd194: dm_q_addr=7'd38;
  8'd195,8'd196,8'd197,8'd198,8'd199: dm_q_addr=7'd39;
  8'd200,8'd201,8'd202,8'd203,8'd204: dm_q_addr=7'd40;
  8'd205,8'd206,8'd207,8'd208,8'd209: dm_q_addr=7'd41;
  8'd210,8'd211,8'd212,8'd213,8'd214: dm_q_addr=7'd42;
  8'd215,8'd216,8'd217,8'd218,8'd219: dm_q_addr=7'd43;
  8'd220,8'd221,8'd222,8'd223,8'd224: dm_q_addr=7'd44;
  8'd225,8'd226,8'd227,8'd228,8'd229: dm_q_addr=7'd45;
  8'd230,8'd231,8'd232,8'd233,8'd234: dm_q_addr=7'd46;
  8'd235,8'd236,8'd237,8'd238,8'd239: dm_q_addr=7'd47;
  8'd240,8'd241,8'd242,8'd243,8'd244: dm_q_addr=7'd48;
  8'd245,8'd246,8'd247,8'd248,8'd249: dm_q_addr=7'd49;
  8'd250,8'd251,8'd252,8'd253,8'd254: dm_q_addr=7'd50;
  8'd255: dm_q_addr=7'd51;
  default: dm_q_addr='0;
 endcase
endfunction

function automatic [2:0] dm_k_bank(input [7:0] i);
 case(i)
  8'd0,8'd1,8'd16,8'd17,8'd32,8'd33,8'd48,8'd49,8'd64,8'd65,8'd80,8'd81,8'd90,8'd91,8'd100,8'd101,8'd110,8'd111,8'd120,8'd121,8'd130,8'd131,8'd140,8'd141,8'd150,8'd151,8'd160,8'd161,8'd170,8'd171,8'd180,8'd181,8'd190,8'd191,8'd200,8'd201,8'd210,8'd211,8'd220,8'd221,8'd230,8'd231,8'd240,8'd241,8'd250,8'd251: dm_k_bank=3'd0;
  8'd2,8'd3,8'd18,8'd19,8'd34,8'd35,8'd50,8'd51,8'd66,8'd67: dm_k_bank=3'd1;
  8'd4,8'd5,8'd20,8'd21,8'd36,8'd37,8'd52,8'd53,8'd68,8'd69: dm_k_bank=3'd2;
  8'd6,8'd7,8'd22,8'd23,8'd38,8'd39,8'd54,8'd55,8'd70,8'd71: dm_k_bank=3'd3;
  8'd8,8'd9,8'd24,8'd25,8'd40,8'd41,8'd56,8'd57,8'd72,8'd73,8'd82,8'd83,8'd92,8'd93,8'd102,8'd103,8'd112,8'd113,8'd122,8'd123,8'd132,8'd133,8'd142,8'd143,8'd152,8'd153,8'd162,8'd163,8'd172,8'd173,8'd182,8'd183,8'd192,8'd193,8'd202,8'd203,8'd212,8'd213,8'd222,8'd223,8'd232,8'd233,8'd242,8'd243,8'd252,8'd253: dm_k_bank=3'd4;
  8'd10,8'd11,8'd26,8'd27,8'd42,8'd43,8'd58,8'd59,8'd74,8'd75,8'd84,8'd85,8'd94,8'd95,8'd104,8'd105,8'd114,8'd115,8'd124,8'd125,8'd134,8'd135,8'd144,8'd145,8'd154,8'd155,8'd164,8'd165,8'd174,8'd175,8'd184,8'd185,8'd194,8'd195,8'd204,8'd205,8'd214,8'd215,8'd224,8'd225,8'd234,8'd235,8'd244,8'd245,8'd254,8'd255: dm_k_bank=3'd5;
  8'd12,8'd13,8'd28,8'd29,8'd44,8'd45,8'd60,8'd61,8'd76,8'd77,8'd86,8'd87,8'd96,8'd97,8'd106,8'd107,8'd116,8'd117,8'd126,8'd127,8'd136,8'd137,8'd146,8'd147,8'd156,8'd157,8'd166,8'd167,8'd176,8'd177,8'd186,8'd187,8'd196,8'd197,8'd206,8'd207,8'd216,8'd217,8'd226,8'd227,8'd236,8'd237,8'd246,8'd247: dm_k_bank=3'd6;
  8'd14,8'd15,8'd30,8'd31,8'd46,8'd47,8'd62,8'd63,8'd78,8'd79,8'd88,8'd89,8'd98,8'd99,8'd108,8'd109,8'd118,8'd119,8'd128,8'd129,8'd138,8'd139,8'd148,8'd149,8'd158,8'd159,8'd168,8'd169,8'd178,8'd179,8'd188,8'd189,8'd198,8'd199,8'd208,8'd209,8'd218,8'd219,8'd228,8'd229,8'd238,8'd239,8'd248,8'd249: dm_k_bank=3'd7;
  default: dm_k_bank='0;
 endcase
endfunction

function automatic [6:0] dm_k_addr(input [7:0] i);
 case(i)
  8'd0,8'd8,8'd10,8'd12,8'd14: dm_k_addr=7'd40;
  8'd1,8'd9,8'd11,8'd13,8'd15: dm_k_addr=7'd41;
  8'd16,8'd24,8'd26,8'd28,8'd30: dm_k_addr=7'd42;
  8'd17,8'd25,8'd27,8'd29,8'd31: dm_k_addr=7'd43;
  8'd32,8'd40,8'd42,8'd44,8'd46: dm_k_addr=7'd44;
  8'd33,8'd41,8'd43,8'd45,8'd47: dm_k_addr=7'd45;
  8'd48,8'd56,8'd58,8'd60,8'd62: dm_k_addr=7'd46;
  8'd49,8'd57,8'd59,8'd61,8'd63: dm_k_addr=7'd47;
  8'd64,8'd72,8'd74,8'd76,8'd78: dm_k_addr=7'd48;
  8'd65,8'd73,8'd75,8'd77,8'd79: dm_k_addr=7'd49;
  8'd80,8'd82,8'd84,8'd86,8'd88: dm_k_addr=7'd50;
  8'd81,8'd83,8'd85,8'd87,8'd89: dm_k_addr=7'd51;
  8'd90,8'd92,8'd94,8'd96,8'd98: dm_k_addr=7'd52;
  8'd91,8'd93,8'd95,8'd97,8'd99: dm_k_addr=7'd53;
  8'd100,8'd102,8'd104,8'd106,8'd108: dm_k_addr=7'd54;
  8'd101,8'd103,8'd105,8'd107,8'd109: dm_k_addr=7'd55;
  8'd110,8'd112,8'd114,8'd116,8'd118: dm_k_addr=7'd56;
  8'd111,8'd113,8'd115,8'd117,8'd119: dm_k_addr=7'd57;
  8'd120,8'd122,8'd124,8'd126,8'd128: dm_k_addr=7'd58;
  8'd121,8'd123,8'd125,8'd127,8'd129: dm_k_addr=7'd59;
  8'd130,8'd132,8'd134,8'd136,8'd138: dm_k_addr=7'd60;
  8'd131,8'd133,8'd135,8'd137,8'd139: dm_k_addr=7'd61;
  8'd140,8'd142,8'd144,8'd146,8'd148: dm_k_addr=7'd62;
  8'd141,8'd143,8'd145,8'd147,8'd149: dm_k_addr=7'd63;
  8'd150,8'd152,8'd154,8'd156,8'd158: dm_k_addr=7'd64;
  8'd151,8'd153,8'd155,8'd157,8'd159: dm_k_addr=7'd65;
  8'd2,8'd4,8'd6,8'd160,8'd162,8'd164,8'd166,8'd168: dm_k_addr=7'd66;
  8'd3,8'd5,8'd7,8'd161,8'd163,8'd165,8'd167,8'd169: dm_k_addr=7'd67;
  8'd18,8'd20,8'd22,8'd170,8'd172,8'd174,8'd176,8'd178: dm_k_addr=7'd68;
  8'd19,8'd21,8'd23,8'd171,8'd173,8'd175,8'd177,8'd179: dm_k_addr=7'd69;
  8'd34,8'd36,8'd38,8'd180,8'd182,8'd184,8'd186,8'd188: dm_k_addr=7'd70;
  8'd35,8'd37,8'd39,8'd181,8'd183,8'd185,8'd187,8'd189: dm_k_addr=7'd71;
  8'd50,8'd52,8'd54,8'd190,8'd192,8'd194,8'd196,8'd198: dm_k_addr=7'd72;
  8'd51,8'd53,8'd55,8'd191,8'd193,8'd195,8'd197,8'd199: dm_k_addr=7'd73;
  8'd66,8'd68,8'd70,8'd200,8'd202,8'd204,8'd206,8'd208: dm_k_addr=7'd74;
  8'd67,8'd69,8'd71,8'd201,8'd203,8'd205,8'd207,8'd209: dm_k_addr=7'd75;
  8'd210,8'd212,8'd214,8'd216,8'd218: dm_k_addr=7'd76;
  8'd211,8'd213,8'd215,8'd217,8'd219: dm_k_addr=7'd77;
  8'd220,8'd222,8'd224,8'd226,8'd228: dm_k_addr=7'd78;
  8'd221,8'd223,8'd225,8'd227,8'd229: dm_k_addr=7'd79;
  8'd230,8'd232,8'd234,8'd236,8'd238: dm_k_addr=7'd80;
  8'd231,8'd233,8'd235,8'd237,8'd239: dm_k_addr=7'd81;
  8'd240,8'd242,8'd244,8'd246,8'd248: dm_k_addr=7'd82;
  8'd241,8'd243,8'd245,8'd247,8'd249: dm_k_addr=7'd83;
  8'd250,8'd252,8'd254: dm_k_addr=7'd84;
  8'd251,8'd253,8'd255: dm_k_addr=7'd85;
  default: dm_k_addr='0;
 endcase
endfunction

function automatic [2:0] dm_free_bank(input [5:0] i);
 case(i)
  6'd0,6'd1,6'd2,6'd3,6'd4,6'd5,6'd6,6'd7,6'd8,6'd9,6'd10,6'd11,6'd12,6'd13,6'd14,6'd15,6'd16,6'd17: dm_free_bank=3'd1;
  6'd18,6'd19,6'd20,6'd21,6'd22,6'd23,6'd24,6'd25,6'd26,6'd27,6'd28,6'd29,6'd30,6'd31,6'd32,6'd33,6'd34,6'd35,6'd36,6'd37: dm_free_bank=3'd2;
  6'd38,6'd39,6'd40,6'd41,6'd42,6'd43,6'd44,6'd45,6'd46,6'd47,6'd48,6'd49,6'd50,6'd51,6'd52,6'd53,6'd54,6'd55,6'd56,6'd57,6'd58,6'd59,6'd60,6'd61,6'd62,6'd63: dm_free_bank=3'd3;
  default: dm_free_bank='0;
 endcase
endfunction

function automatic [6:0] dm_free_addr(input [5:0] i);
 case(i)
  6'd58: dm_free_addr=7'd0;
  6'd59: dm_free_addr=7'd1;
  6'd60: dm_free_addr=7'd2;
  6'd61: dm_free_addr=7'd3;
  6'd62: dm_free_addr=7'd4;
  6'd63: dm_free_addr=7'd5;
  6'd18,6'd38: dm_free_addr=7'd108;
  6'd19,6'd39: dm_free_addr=7'd109;
  6'd0,6'd20,6'd40: dm_free_addr=7'd110;
  6'd1,6'd21,6'd41: dm_free_addr=7'd111;
  6'd2,6'd22,6'd42: dm_free_addr=7'd112;
  6'd3,6'd23,6'd43: dm_free_addr=7'd113;
  6'd4,6'd24,6'd44: dm_free_addr=7'd114;
  6'd5,6'd25,6'd45: dm_free_addr=7'd115;
  6'd6,6'd26,6'd46: dm_free_addr=7'd116;
  6'd7,6'd27,6'd47: dm_free_addr=7'd117;
  6'd8,6'd28,6'd48: dm_free_addr=7'd118;
  6'd9,6'd29,6'd49: dm_free_addr=7'd119;
  6'd10,6'd30,6'd50: dm_free_addr=7'd120;
  6'd11,6'd31,6'd51: dm_free_addr=7'd121;
  6'd12,6'd32,6'd52: dm_free_addr=7'd122;
  6'd13,6'd33,6'd53: dm_free_addr=7'd123;
  6'd14,6'd34,6'd54: dm_free_addr=7'd124;
  6'd15,6'd35,6'd55: dm_free_addr=7'd125;
  6'd16,6'd36,6'd56: dm_free_addr=7'd126;
  6'd17,6'd37,6'd57: dm_free_addr=7'd127;
  default: dm_free_addr='0;
 endcase
endfunction

function automatic [2:0] dm_hq_bank(input [2:0] slot,input half);
 case({slot,half})
  4'd0,4'd1,4'd2,4'd3,4'd4,4'd5,4'd6,4'd7,4'd8,4'd9,4'd10,4'd11,4'd12,4'd13,4'd14,4'd15: dm_hq_bank=3'd1;
  default: dm_hq_bank='0;
 endcase
endfunction

function automatic [6:0] dm_hq_addr(input [2:0] slot,input half);
 case({slot,half})
  4'd0: dm_hq_addr=7'd110;
  4'd1: dm_hq_addr=7'd111;
  4'd2: dm_hq_addr=7'd112;
  4'd3: dm_hq_addr=7'd113;
  4'd4: dm_hq_addr=7'd114;
  4'd5: dm_hq_addr=7'd115;
  4'd6: dm_hq_addr=7'd116;
  4'd7: dm_hq_addr=7'd117;
  4'd8: dm_hq_addr=7'd118;
  4'd9: dm_hq_addr=7'd119;
  4'd10: dm_hq_addr=7'd120;
  4'd11: dm_hq_addr=7'd121;
  4'd12: dm_hq_addr=7'd122;
  4'd13: dm_hq_addr=7'd123;
  4'd14: dm_hq_addr=7'd124;
  4'd15: dm_hq_addr=7'd125;
  default: dm_hq_addr='0;
 endcase
endfunction

function automatic [2:0] dm_g_bank(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd0,7'd1,7'd32,7'd35,7'd38,7'd41,7'd44,7'd47,7'd50,7'd53,7'd56,7'd59,7'd62,7'd65,7'd68,7'd71,7'd74,7'd77,7'd80,7'd83,7'd86,7'd89,7'd92,7'd95,7'd98,7'd101,7'd104,7'd107,7'd110,7'd113,7'd116,7'd119,7'd122,7'd125: dm_g_bank=3'd1;
  7'd2,7'd3,7'd4,7'd5,7'd6,7'd7,7'd8,7'd9,7'd10,7'd11,7'd12,7'd13,7'd14,7'd15,7'd16,7'd17,7'd18,7'd19,7'd20,7'd21,7'd33,7'd36,7'd39,7'd42,7'd45,7'd48,7'd51,7'd54,7'd57,7'd60,7'd63,7'd66,7'd69,7'd72,7'd75,7'd78,7'd81,7'd84,7'd87,7'd90,7'd93,7'd96,7'd99,7'd102,7'd105,7'd108,7'd111,7'd114,7'd117,7'd120,7'd123,7'd126: dm_g_bank=3'd2;
  7'd22,7'd23,7'd24,7'd25,7'd26,7'd27,7'd28,7'd29,7'd30,7'd31,7'd34,7'd37,7'd40,7'd43,7'd46,7'd49,7'd52,7'd55,7'd58,7'd61,7'd64,7'd67,7'd70,7'd73,7'd76,7'd79,7'd82,7'd85,7'd88,7'd91,7'd94,7'd97,7'd100,7'd103,7'd106,7'd109,7'd112,7'd115,7'd118,7'd121,7'd124,7'd127: dm_g_bank=3'd3;
  default: dm_g_bank='0;
 endcase
endfunction

function automatic [6:0] dm_g_addr(input [3:0] slot,input [2:0] block_id);
 case({slot,block_id})
  7'd32,7'd33,7'd34: dm_g_addr=7'd0;
  7'd35,7'd36,7'd37: dm_g_addr=7'd1;
  7'd38,7'd39,7'd40: dm_g_addr=7'd2;
  7'd41,7'd42,7'd43: dm_g_addr=7'd3;
  7'd44,7'd45,7'd46: dm_g_addr=7'd4;
  7'd47,7'd48,7'd49: dm_g_addr=7'd5;
  7'd50,7'd51,7'd52: dm_g_addr=7'd6;
  7'd53,7'd54,7'd55: dm_g_addr=7'd7;
  7'd56,7'd57,7'd58: dm_g_addr=7'd8;
  7'd59,7'd60,7'd61: dm_g_addr=7'd9;
  7'd62,7'd63,7'd64: dm_g_addr=7'd10;
  7'd65,7'd66,7'd67: dm_g_addr=7'd11;
  7'd68,7'd69,7'd70: dm_g_addr=7'd12;
  7'd71,7'd72,7'd73: dm_g_addr=7'd13;
  7'd74,7'd75,7'd76: dm_g_addr=7'd14;
  7'd77,7'd78,7'd79: dm_g_addr=7'd15;
  7'd80,7'd81,7'd82: dm_g_addr=7'd16;
  7'd83,7'd84,7'd85: dm_g_addr=7'd17;
  7'd86,7'd87,7'd88: dm_g_addr=7'd18;
  7'd89,7'd90,7'd91: dm_g_addr=7'd19;
  7'd92,7'd93,7'd94: dm_g_addr=7'd20;
  7'd95,7'd96,7'd97: dm_g_addr=7'd21;
  7'd98,7'd99,7'd100: dm_g_addr=7'd22;
  7'd101,7'd102,7'd103: dm_g_addr=7'd23;
  7'd104,7'd105,7'd106: dm_g_addr=7'd24;
  7'd107,7'd108,7'd109: dm_g_addr=7'd25;
  7'd110,7'd111,7'd112: dm_g_addr=7'd26;
  7'd113,7'd114,7'd115: dm_g_addr=7'd27;
  7'd116,7'd117,7'd118: dm_g_addr=7'd28;
  7'd119,7'd120,7'd121: dm_g_addr=7'd29;
  7'd122,7'd123,7'd124: dm_g_addr=7'd30;
  7'd125,7'd126,7'd127: dm_g_addr=7'd31;
  7'd2,7'd22: dm_g_addr=7'd108;
  7'd3,7'd23: dm_g_addr=7'd109;
  7'd4,7'd24: dm_g_addr=7'd110;
  7'd5,7'd25: dm_g_addr=7'd111;
  7'd6,7'd26: dm_g_addr=7'd112;
  7'd7,7'd27: dm_g_addr=7'd113;
  7'd8,7'd28: dm_g_addr=7'd114;
  7'd9,7'd29: dm_g_addr=7'd115;
  7'd10,7'd30: dm_g_addr=7'd116;
  7'd11,7'd31: dm_g_addr=7'd117;
  7'd12: dm_g_addr=7'd118;
  7'd13: dm_g_addr=7'd119;
  7'd14: dm_g_addr=7'd120;
  7'd15: dm_g_addr=7'd121;
  7'd16: dm_g_addr=7'd122;
  7'd17: dm_g_addr=7'd123;
  7'd18: dm_g_addr=7'd124;
  7'd19: dm_g_addr=7'd125;
  7'd0,7'd20: dm_g_addr=7'd126;
  7'd1,7'd21: dm_g_addr=7'd127;
  default: dm_g_addr='0;
 endcase
endfunction

function automatic [2:0] dm_pc_bank(input [7:0] i);
 case(i)
  8'd0,8'd1,8'd2,8'd3,8'd12,8'd15,8'd18,8'd21,8'd24,8'd27,8'd30,8'd33,8'd36,8'd39,8'd42,8'd45,8'd48,8'd51,8'd54,8'd57,8'd60,8'd63,8'd66,8'd69,8'd72,8'd75,8'd78,8'd81,8'd84,8'd87,8'd90,8'd93,8'd96,8'd99,8'd102,8'd105,8'd108,8'd111,8'd114,8'd117,8'd120,8'd123,8'd126,8'd129,8'd132,8'd135,8'd138,8'd141,8'd144,8'd147,8'd150,8'd153,8'd156,8'd159,8'd162,8'd165,8'd168,8'd171,8'd174,8'd177,8'd180,8'd183,8'd186,8'd189,8'd192,8'd195,8'd198,8'd201,8'd204,8'd207,8'd210,8'd213,8'd216,8'd219,8'd222,8'd225,8'd228,8'd231,8'd234,8'd237,8'd240,8'd243,8'd246,8'd249,8'd252,8'd255: dm_pc_bank=3'd1;
  8'd4,8'd5,8'd6,8'd7,8'd13,8'd16,8'd19,8'd22,8'd25,8'd28,8'd31,8'd34,8'd37,8'd40,8'd43,8'd46,8'd49,8'd52,8'd55,8'd58,8'd61,8'd64,8'd67,8'd70,8'd73,8'd76,8'd79,8'd82,8'd85,8'd88,8'd91,8'd94,8'd97,8'd100,8'd103,8'd106,8'd109,8'd112,8'd115,8'd118,8'd121,8'd124,8'd127,8'd130,8'd133,8'd136,8'd139,8'd142,8'd145,8'd148,8'd151,8'd154,8'd157,8'd160,8'd163,8'd166,8'd169,8'd172,8'd175,8'd178,8'd181,8'd184,8'd187,8'd190,8'd193,8'd196,8'd199,8'd202,8'd205,8'd208,8'd211,8'd214,8'd217,8'd220,8'd223,8'd226,8'd229,8'd232,8'd235,8'd238,8'd241,8'd244,8'd247,8'd250,8'd253: dm_pc_bank=3'd2;
  8'd8,8'd9,8'd10,8'd11,8'd14,8'd17,8'd20,8'd23,8'd26,8'd29,8'd32,8'd35,8'd38,8'd41,8'd44,8'd47,8'd50,8'd53,8'd56,8'd59,8'd62,8'd65,8'd68,8'd71,8'd74,8'd77,8'd80,8'd83,8'd86,8'd89,8'd92,8'd95,8'd98,8'd101,8'd104,8'd107,8'd110,8'd113,8'd116,8'd119,8'd122,8'd125,8'd128,8'd131,8'd134,8'd137,8'd140,8'd143,8'd146,8'd149,8'd152,8'd155,8'd158,8'd161,8'd164,8'd167,8'd170,8'd173,8'd176,8'd179,8'd182,8'd185,8'd188,8'd191,8'd194,8'd197,8'd200,8'd203,8'd206,8'd209,8'd212,8'd215,8'd218,8'd221,8'd224,8'd227,8'd230,8'd233,8'd236,8'd239,8'd242,8'd245,8'd248,8'd251,8'd254: dm_pc_bank=3'd3;
  default: dm_pc_bank='0;
 endcase
endfunction

function automatic [6:0] dm_pc_addr(input [7:0] i);
 case(i)
  8'd12,8'd13,8'd14: dm_pc_addr=7'd0;
  8'd15,8'd16,8'd17: dm_pc_addr=7'd1;
  8'd18,8'd19,8'd20: dm_pc_addr=7'd2;
  8'd21,8'd22,8'd23: dm_pc_addr=7'd3;
  8'd24,8'd25,8'd26: dm_pc_addr=7'd4;
  8'd27,8'd28,8'd29: dm_pc_addr=7'd5;
  8'd30,8'd31,8'd32: dm_pc_addr=7'd6;
  8'd33,8'd34,8'd35: dm_pc_addr=7'd7;
  8'd36,8'd37,8'd38: dm_pc_addr=7'd8;
  8'd39,8'd40,8'd41: dm_pc_addr=7'd9;
  8'd42,8'd43,8'd44: dm_pc_addr=7'd10;
  8'd45,8'd46,8'd47: dm_pc_addr=7'd11;
  8'd48,8'd49,8'd50: dm_pc_addr=7'd12;
  8'd51,8'd52,8'd53: dm_pc_addr=7'd13;
  8'd54,8'd55,8'd56: dm_pc_addr=7'd14;
  8'd57,8'd58,8'd59: dm_pc_addr=7'd15;
  8'd60,8'd61,8'd62: dm_pc_addr=7'd16;
  8'd63,8'd64,8'd65: dm_pc_addr=7'd17;
  8'd66,8'd67,8'd68: dm_pc_addr=7'd18;
  8'd69,8'd70,8'd71: dm_pc_addr=7'd19;
  8'd72,8'd73,8'd74: dm_pc_addr=7'd20;
  8'd75,8'd76,8'd77: dm_pc_addr=7'd21;
  8'd78,8'd79,8'd80: dm_pc_addr=7'd22;
  8'd81,8'd82,8'd83: dm_pc_addr=7'd23;
  8'd84,8'd85,8'd86: dm_pc_addr=7'd24;
  8'd87,8'd88,8'd89: dm_pc_addr=7'd25;
  8'd90,8'd91,8'd92: dm_pc_addr=7'd26;
  8'd93,8'd94,8'd95: dm_pc_addr=7'd27;
  8'd96,8'd97,8'd98: dm_pc_addr=7'd28;
  8'd99,8'd100,8'd101: dm_pc_addr=7'd29;
  8'd102,8'd103,8'd104: dm_pc_addr=7'd30;
  8'd105,8'd106,8'd107: dm_pc_addr=7'd31;
  8'd108,8'd109,8'd110: dm_pc_addr=7'd32;
  8'd111,8'd112,8'd113: dm_pc_addr=7'd33;
  8'd114,8'd115,8'd116: dm_pc_addr=7'd34;
  8'd117,8'd118,8'd119: dm_pc_addr=7'd35;
  8'd120,8'd121,8'd122: dm_pc_addr=7'd36;
  8'd123,8'd124,8'd125: dm_pc_addr=7'd37;
  8'd126,8'd127,8'd128: dm_pc_addr=7'd38;
  8'd129,8'd130,8'd131: dm_pc_addr=7'd39;
  8'd132,8'd133,8'd134: dm_pc_addr=7'd40;
  8'd135,8'd136,8'd137: dm_pc_addr=7'd41;
  8'd138,8'd139,8'd140: dm_pc_addr=7'd42;
  8'd141,8'd142,8'd143: dm_pc_addr=7'd43;
  8'd144,8'd145,8'd146: dm_pc_addr=7'd44;
  8'd147,8'd148,8'd149: dm_pc_addr=7'd45;
  8'd150,8'd151,8'd152: dm_pc_addr=7'd46;
  8'd153,8'd154,8'd155: dm_pc_addr=7'd47;
  8'd156,8'd157,8'd158: dm_pc_addr=7'd48;
  8'd159,8'd160,8'd161: dm_pc_addr=7'd49;
  8'd162,8'd163,8'd164: dm_pc_addr=7'd50;
  8'd165,8'd166,8'd167: dm_pc_addr=7'd51;
  8'd168,8'd169,8'd170: dm_pc_addr=7'd52;
  8'd171,8'd172,8'd173: dm_pc_addr=7'd53;
  8'd174,8'd175,8'd176: dm_pc_addr=7'd54;
  8'd177,8'd178,8'd179: dm_pc_addr=7'd55;
  8'd180,8'd181,8'd182: dm_pc_addr=7'd56;
  8'd183,8'd184,8'd185: dm_pc_addr=7'd57;
  8'd186,8'd187,8'd188: dm_pc_addr=7'd58;
  8'd189,8'd190,8'd191: dm_pc_addr=7'd59;
  8'd192,8'd193,8'd194: dm_pc_addr=7'd60;
  8'd195,8'd196,8'd197: dm_pc_addr=7'd61;
  8'd198,8'd199,8'd200: dm_pc_addr=7'd62;
  8'd201,8'd202,8'd203: dm_pc_addr=7'd63;
  8'd204,8'd205,8'd206: dm_pc_addr=7'd64;
  8'd207,8'd208,8'd209: dm_pc_addr=7'd65;
  8'd210,8'd211,8'd212: dm_pc_addr=7'd66;
  8'd213,8'd214,8'd215: dm_pc_addr=7'd67;
  8'd216,8'd217,8'd218: dm_pc_addr=7'd68;
  8'd219,8'd220,8'd221: dm_pc_addr=7'd69;
  8'd222,8'd223,8'd224: dm_pc_addr=7'd70;
  8'd225,8'd226,8'd227: dm_pc_addr=7'd71;
  8'd228,8'd229,8'd230: dm_pc_addr=7'd72;
  8'd231,8'd232,8'd233: dm_pc_addr=7'd73;
  8'd234,8'd235,8'd236: dm_pc_addr=7'd74;
  8'd237,8'd238,8'd239: dm_pc_addr=7'd75;
  8'd0,8'd4,8'd8,8'd240,8'd241,8'd242: dm_pc_addr=7'd76;
  8'd1,8'd5,8'd9,8'd243,8'd244,8'd245: dm_pc_addr=7'd77;
  8'd2,8'd6,8'd10,8'd246,8'd247,8'd248: dm_pc_addr=7'd78;
  8'd3,8'd7,8'd11,8'd249,8'd250,8'd251: dm_pc_addr=7'd79;
  8'd252,8'd253,8'd254: dm_pc_addr=7'd80;
  8'd255: dm_pc_addr=7'd81;
  default: dm_pc_addr='0;
 endcase
endfunction
