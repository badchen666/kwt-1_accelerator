// Physical 128x32 shared parity banks, including the later Y owner in bank0.
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_shared_lane0")) data_audit_3(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.reset_clients),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[0].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[0].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[0].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop || dut.u_kwt_engine.compute.layer.main.y_ring.pop)}),
 .retire_address0(dut.u_kwt_engine.compute.layer.v_done?((int'(dut.u_kwt_engine.compute.layer.main.y_ring.m_slot)%2)*64+consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.m_slot]):(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head])*64+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*4+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair))),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_shared_lane1")) data_audit_4(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[1].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[1].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.shared.parity[1].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop}),
 .retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head])*64+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*4+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair)),.retire_address1(0));
