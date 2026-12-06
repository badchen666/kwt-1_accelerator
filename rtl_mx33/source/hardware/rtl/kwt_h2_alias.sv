// Interface-only adapter selected by the H2 comparison file list.
`ifdef KWT_H2_COMPARE
module kwt_h16_matrix(
 input clk,rst_n,phase_a,
 input [4:0] cmd_valid,output [4:0] cmd_ready,
 input [3:0] cmd_op[0:4],input [6:0] cmd_row[0:4],
 input [7:0] cmd_epoch[0:4],input [3:0] cmd_version[0:4],input [4:0] cmd_slot,
 input a_load_valid,output a_load_ready,input [2:0] a_load_group,
 input a_load_slot,input [2:0] a_load_block,input [263:0] a_load_data,
 input b_load_valid,output b_load_ready,input [3:0] b_load_bank,
 input [6:0] b_load_address,input [263:0] b_load_data,input b_load_shadow,
 output [15:0] m_valid,input [15:0] m_ready,
 output [31:0] m_data[0:15],m_tag[0:15],output [15:0] m_error,
 output [4:0] row_input_done,output [4:0] active_groups,
 output [3:0] reserved[0:15]
);
 kwt_h2_matrix implementation(
  .clk(clk),
  .rst_n(rst_n),
  .phase_a(phase_a),
  .cmd_valid(cmd_valid),
  .cmd_ready(cmd_ready),
  .cmd_op(cmd_op),
  .cmd_row(cmd_row),
  .cmd_epoch(cmd_epoch),
  .cmd_version(cmd_version),
  .cmd_slot(cmd_slot),
  .a_load_valid(a_load_valid),
  .a_load_ready(a_load_ready),
  .a_load_group(a_load_group),
  .a_load_slot(a_load_slot),
  .a_load_block(a_load_block),
  .a_load_data(a_load_data),
  .b_load_valid(b_load_valid),
  .b_load_ready(b_load_ready),
  .b_load_bank(b_load_bank),
  .b_load_address(b_load_address),
  .b_load_data(b_load_data),
  .b_load_shadow(b_load_shadow),
  .m_valid(m_valid),
  .m_ready(m_ready),
  .m_data(m_data),
  .m_tag(m_tag),
  .m_error(m_error),
  .row_input_done(row_input_done),
  .active_groups(active_groups),
  .reserved(reserved));
endmodule
`endif
