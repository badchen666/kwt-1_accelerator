module round4_sram_tap #(parameter ADDR_W=10)(
 input read_en,input [ADDR_W-1:0] read_address,output [31:0] read_data,input [31:0] backing_data,
 input write_en,input [ADDR_W-1:0] write_address,input [31:0] write_data);
 assign read_data=backing_data;
endmodule
