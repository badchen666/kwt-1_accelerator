`ifndef KWT_QUANT4_LINKS_SVH
`define KWT_QUANT4_LINKS_SVH
`include "kwt_quant_links.svh"
`define KWT_Q4_DECLARE(N) \
 wire N``_reset_n; \
 wire [3:0] N``_cmd_valid,N``_cmd_ready,N``_s_valid,N``_s_ready,N``_s_last,N``_m_valid,N``_m_ready,N``_status_valid,N``_status_ready; \
 wire [5:0] N``_cmd_length[0:3]; \
 wire [31:0] N``_cmd_tag[0:3],N``_s_data_hi[0:3],N``_s_data[0:3],N``_m_tag[0:3],N``_status_tag[0:3]; \
 wire [263:0] N``_m_data[0:3]; \
 wire [1:0] N``_status_code[0:3];
`endif
