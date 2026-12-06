`ifdef KWT_S1
 localparam SQ_OTHER0=3,SQ_OTHER1=2;
`else
 localparam SQ_OTHER0=2,SQ_OTHER1=3;
`endif
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant_shared_bank0")) data_audit_20(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.pool_reset_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[0].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[0].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[0].storage.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER0].quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER0].quant.quant.m_ready),(dut.u_kwt_engine.compute.layer.quantizers[0].quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[0].quant.quant.m_ready)}),
 .retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[0].quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[0].quant.quant.output_index)),
 .retire_address1(64+int'(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER0].quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER0].quant.quant.output_index)));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant_shared_bank1")) data_audit_21(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.pool_reset_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[1].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[1].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.shared_quant_payload.banks[1].storage.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER1].quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER1].quant.quant.m_ready),(dut.u_kwt_engine.compute.layer.quantizers[1].quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[1].quant.quant.m_ready)}),
 .retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[1].quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[1].quant.quant.output_index)),
 .retire_address1(64+int'(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER1].quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[SQ_OTHER1].quant.quant.output_index)));
