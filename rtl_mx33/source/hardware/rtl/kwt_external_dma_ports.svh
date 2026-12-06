 output ext_r_valid,input ext_r_ready,output [31:0] ext_r_addr,output [15:0] ext_r_tag,
 input ext_r_rsp_valid,output ext_r_rsp_ready,input [255:0] ext_r_rsp_data,input [15:0] ext_r_rsp_tag,input ext_r_rsp_error,
 output ext_w_valid,input ext_w_ready,output [31:0] ext_w_addr,output [255:0] ext_w_data,output [31:0] ext_w_mask,output [15:0] ext_w_tag,
 input ext_w_rsp_valid,input [15:0] ext_w_rsp_tag,input ext_w_rsp_error,input ext_idle,ext_fault,output ext_stop,
