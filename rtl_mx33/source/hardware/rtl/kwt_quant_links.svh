`ifndef KWT_QUANT_LINKS_SVH
`define KWT_QUANT_LINKS_SVH
`define KWT_Q_DECLARE(N) \
 wire N``_reset_n; \
 wire [1:0] N``_cmd_valid,N``_cmd_ready,N``_s_valid,N``_s_ready,N``_s_last,N``_m_valid,N``_m_ready,N``_status_valid,N``_status_ready; \
 wire [5:0] N``_cmd_length[0:1]; \
 wire [31:0] N``_cmd_tag[0:1],N``_s_data_hi[0:1],N``_s_data[0:1],N``_m_tag[0:1],N``_status_tag[0:1]; \
 wire [263:0] N``_m_data[0:1]; \
 wire [1:0] N``_status_code[0:1];
`define KWT_Q_CONNECT(N) \
 .shared_reset_n(N``_reset_n), \
 .shared_cmd_valid(N``_cmd_valid),.shared_cmd_ready(N``_cmd_ready),.shared_cmd_length(N``_cmd_length),.shared_cmd_tag(N``_cmd_tag), \
 .shared_s_valid(N``_s_valid),.shared_s_ready(N``_s_ready),.shared_s_data(N``_s_data),.shared_s_data_hi(N``_s_data_hi),.shared_s_last(N``_s_last), \
 .shared_m_valid(N``_m_valid),.shared_m_ready(N``_m_ready),.shared_m_data(N``_m_data),.shared_m_tag(N``_m_tag), \
 .shared_status_valid(N``_status_valid),.shared_status_ready(N``_status_ready),.shared_status_code(N``_status_code),.shared_status_tag(N``_status_tag),
`endif
