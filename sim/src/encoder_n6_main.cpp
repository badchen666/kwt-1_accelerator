// Real KWT-1 PV->A->Wc->Q8.8 residual->LN->signed-MXFP8 N6 regression.
#define main attention_original_main_unused
#include "../../attention_top/sim/src/attention_main_2x2.cpp"
#undef main

namespace {
const uint32_t WC_BASE = 0x1C000;
const uint32_t N6_PARAM_BASE = 0x7D000;
const uint32_t N6_X_BASE = 0x61000;
const char* OUT_DIR = "results/encoder_n6";

uint32_t wideWord(const uint32_t* words, int bit) {
    uint64_t value = static_cast<uint64_t>(words[bit / 32]) >> (bit % 32);
    if (bit % 32) value |= static_cast<uint64_t>(words[bit / 32 + 1]) << (32 - bit % 32);
    return static_cast<uint32_t>(value);
}

int16_t q88Code(float value) {
    const long code = std::lrint(static_cast<double>(value) * 256.0);
    if (code < -32768 || code > 32767) throw std::runtime_error("Q8.8 input parameter out of range");
    return static_cast<int16_t>(code);
}

void writeQ88Words(Hardware& hw, uint32_t base, const Matrix& values) {
    if (values.data.size() != 64) throw std::runtime_error("N6 parameter vector must have 64 entries");
    for (int line = 0; line < 4; ++line) {
        std::array<uint32_t, 8> words{};
        for (int index = 0; index < 16; ++index) {
            const uint16_t code = static_cast<uint16_t>(q88Code(values.at(0, line * 16 + index)));
            words[index / 2] |= static_cast<uint32_t>(code) << ((index % 2) * 16);
        }
        hw.initWrite(base + line * 32, words);
    }
}

void initializeN6Inputs(Hardware& hw, const Matrix& x, const Matrix& gamma,
                        const Matrix& beta, const Matrix& bias) {
    writeQ88Words(hw, N6_PARAM_BASE, gamma);
    writeQ88Words(hw, N6_PARAM_BASE + 128, beta);
    writeQ88Words(hw, N6_PARAM_BASE + 256, bias);
    // Each 32-byte line holds four consecutive two-row/two-column Q8.8 beats.
    for (int rg = 0; rg < 50; ++rg) for (int line = 0; line < 8; ++line) {
        std::array<uint32_t, 8> words{};
        for (int beat = 0; beat < 4; ++beat) for (int lane = 0; lane < 4; ++lane) {
            const int row = rg * 2 + lane / 2;
            const int col = (line * 4 + beat) * 2 + lane % 2;
            const uint16_t code = row < 99 ? static_cast<uint16_t>(q88Code(x.at(row, col))) : 0;
            const int index = beat * 4 + lane;
            words[index / 2] |= static_cast<uint32_t>(code) << ((index % 2) * 16);
        }
        hw.initWrite(N6_X_BASE + (rg * 8 + line) * 32, words);
    }
}

struct N6Capture {
    std::vector<uint64_t> raw = std::vector<uint64_t>(50 * 32 * 4, 0);
    std::vector<uint8_t> raw_sign = std::vector<uint8_t>(50 * 32 * 4, 0);
    std::vector<uint16_t> awc = std::vector<uint16_t>(50 * 32 * 4, 0);
    std::vector<uint16_t> residual = std::vector<uint16_t>(100 * 64, 0);
    std::vector<uint16_t> y = std::vector<uint16_t>(100 * 64, 0);
    std::vector<uint8_t> y_error = std::vector<uint8_t>(100 * 64, 0);
    std::array<bool, 1600> acc_seen{};
    std::array<bool, 1600> residual_seen{}, y_seen{};
    std::array<bool, 100> entry_seen{};
    std::array<std::array<uint32_t, 16>, 100> entry_data{};
    std::array<uint32_t, 100> entry_scale{};
    std::array<uint64_t, 50> residual_first{}, residual_last{}, y_first{}, y_last{}, entry_first{}, entry_last{};
    uint64_t acc_count = 0, residual_count = 0, y_count = 0, entry_count = 0;
    uint64_t first_group_cycle = 0, last_group_cycle = 0, max_group_interval = 0;

    void process(Hardware& hw) {
        if (hw.dut->n6_dbg_acc_q88_valid) {
            if (!hw.dut->dbg_mxe_acc65_valid) throw std::runtime_error("N6 Q8.8 valid without ACC65 valid");
            const int rg = hw.dut->n6_dbg_acc_q88_row_group;
            const int nt = hw.dut->n6_dbg_acc_q88_col_tile;
            if (rg < 0 || rg >= 50 || nt < 0 || nt >= 32) {
                std::ostringstream message;
                message << "N6 ACC tag out of range: rg=" << rg << " nt=" << nt;
                throw std::runtime_error(message.str());
            }
            const int tile = rg * 32 + nt;
            if (acc_seen[tile]) throw std::runtime_error("N6 duplicate ACC tile");
            acc_seen[tile] = true;
            for (int lane = 0; lane < 4; ++lane) {
                const int index = tile * 4 + lane;
                const int bit = lane * 65;
                const uint64_t low = wideWord(hw.dut->dbg_mxe_acc65_sum.data(), bit);
                const uint64_t high = wideWord(hw.dut->dbg_mxe_acc65_sum.data(), bit + 32);
                raw_sign[index] = wideWord(hw.dut->dbg_mxe_acc65_sum.data(), bit + 64) & 1u;
                raw[index] = low | (high << 32);
                awc[index] = (hw.dut->n6_dbg_acc_q88_data >> (lane * 16)) & 0xFFFFu;
            }
            if (hw.dut->n6_dbg_acc_q88_error) throw std::runtime_error("N6 ACC65 to Q8.8 conversion error");
            ++acc_count;
        }
        if (hw.dut->n6_dbg_residual_valid) {
            const uint32_t tag = hw.dut->n6_dbg_residual_tag;
            if (tag >= 1600 || residual_seen[tag]) throw std::runtime_error("N6 residual tag duplicate/out of range");
            residual_seen[tag] = true;
            const int rg = tag / 32, pair = tag % 32;
            if (pair == 0) residual_first[rg] = hw.cycles;
            if (pair == 31) residual_last[rg] = hw.cycles;
            for (int lane = 0; lane < 4; ++lane) {
                const int index = (rg * 2 + lane / 2) * 64 + pair * 2 + lane % 2;
                residual[index] = (hw.dut->n6_dbg_residual_data >> (lane * 16)) & 0xFFFFu;
            }
            if (hw.dut->n6_dbg_residual_error) throw std::runtime_error("N6 residual Q8.8 overflow");
            ++residual_count;
        }
        if (hw.dut->n6_dbg_y_valid) {
            const int rg = hw.dut->n6_dbg_y_row_group, pair = hw.dut->n6_dbg_y_pair_index;
            const int tag = rg * 32 + pair;
            if (rg < 0 || rg >= 50 || pair < 0 || pair >= 32 || y_seen[tag])
                throw std::runtime_error("N6 Y tag duplicate/out of range rg=" + std::to_string(rg) +
                                         " pair=" + std::to_string(pair) +
                                         " cycle=" + std::to_string(hw.cycles) +
                                         " previous_count=" + std::to_string(y_count));
            y_seen[tag] = true;
            if (pair == 0) y_first[rg] = hw.cycles;
            if (pair == 31) y_last[rg] = hw.cycles;
            for (int lane = 0; lane < 4; ++lane) {
                const int index = (rg * 2 + lane / 2) * 64 + pair * 2 + lane % 2;
                y[index] = (hw.dut->n6_dbg_y_data >> (lane * 16)) & 0xFFFFu;
                y_error[index] = (hw.dut->n6_dbg_y_error >> lane) & 1u;
            }
            if (hw.dut->n6_dbg_y_last != (pair == 31)) throw std::runtime_error("N6 Y last flag mismatch");
            ++y_count;
        }
        if (hw.dut->n6_dbg_fill_valid) {
            const int entry = hw.dut->n6_dbg_fill_entry;
            if (entry < 0 || entry >= 100 || entry_seen[entry]) throw std::runtime_error("N6 Entry duplicate/out of range");
            if (hw.dut->n6_dbg_fill_bank) throw std::runtime_error("N6 Entry did not target AB0");
            entry_seen[entry] = true;
            for (int word = 0; word < 16; ++word) entry_data[entry][word] = hw.dut->n6_dbg_fill_data[word];
            entry_scale[entry] = hw.dut->n6_dbg_fill_scale;
            if (hw.dut->n6_dbg_fill_last != (entry % 2 == 1)) throw std::runtime_error("N6 Entry group-last mismatch");
            const int rg = entry / 2;
            if (entry % 2 == 0) entry_first[rg] = hw.cycles;
            if (!first_group_cycle) first_group_cycle = hw.cycles;
            if (entry % 2 == 1) {
                entry_last[rg] = hw.cycles;
                if (last_group_cycle) max_group_interval = std::max(max_group_interval, hw.cycles - last_group_cycle);
                last_group_cycle = hw.cycles;
            }
            ++entry_count;
        }
    }
};

void dumpTimeline(const std::vector<Interval>& intervals, const N6Capture& capture,
                  uint64_t n6_start, uint64_t params_ready, uint64_t wc_start,
                  uint64_t wc_end, uint64_t n6_done) {
    std::ofstream out(std::string(OUT_DIR) + "/timeline.json");
    out << "{\n  \"n6_start\":" << n6_start << ",\"params_ready\":" << params_ready
        << ",\"wc_start\":" << wc_start << ",\"wc_end\":" << wc_end
        << ",\"n6_done\":" << n6_done << ",\n  \"intervals\":[\n";
    for (size_t i = 0; i < intervals.size(); ++i) {
        const Interval& event = intervals[i];
        out << "    {\"name\":\"" << event.name << "\",\"kind\":\"" << event.kind
            << "\",\"start\":" << event.start << ",\"end\":" << event.end << "}"
            << (i + 1 == intervals.size() ? "\n" : ",\n");
    }
    out << "  ],\n  \"groups\":[\n";
    for (int rg = 0; rg < 25; ++rg) {
        out << "    {\"group\":" << rg
            << ",\"residual_first\":" << capture.residual_first[rg]
            << ",\"residual_last\":" << capture.residual_last[rg]
            << ",\"y_first\":" << capture.y_first[rg]
            << ",\"y_last\":" << capture.y_last[rg]
            << ",\"entry_first\":" << capture.entry_first[rg]
            << ",\"entry_last\":" << capture.entry_last[rg] << "}"
            << (rg == 24 ? "\n" : ",\n");
    }
    out << "  ]\n}\n";
}

void dumpQ88(const std::string& name, const std::vector<uint16_t>& values, size_t count) {
    std::ofstream out(std::string(OUT_DIR) + "/" + name + ".hex");
    for (size_t i = 0; i < count; ++i) out << std::hex << std::setw(4) << std::setfill('0') << values[i] << "\n";
}

void dumpN6(const N6Capture& capture) {
    std::ofstream raw(std::string(OUT_DIR) + "/n6_acc65_raw.hex");
    for (size_t i = 0; i < capture.raw.size(); ++i)
        raw << std::hex << static_cast<unsigned>(capture.raw_sign[i])
            << std::setw(16) << std::setfill('0') << capture.raw[i] << "\n";
    dumpQ88("n6_awc_q88", capture.awc, capture.awc.size());
    dumpQ88("n6_residual_q88", capture.residual, capture.residual.size());
    dumpQ88("n6_y_q88", capture.y, capture.y.size());
    std::ofstream error(std::string(OUT_DIR) + "/n6_y_error.hex");
    for (uint8_t value : capture.y_error) error << static_cast<unsigned>(value) << "\n";
    std::ofstream data(std::string(OUT_DIR) + "/n6_entry_data.hex"), scale(std::string(OUT_DIR) + "/n6_entry_scale.hex");
    for (int entry = 0; entry < 50; ++entry) {
        for (int word = 31; word >= 0; --word)
            data << std::hex << std::setw(8) << std::setfill('0') << capture.entry_data[entry][word];
        data << "\n" << std::flush;
        scale << std::hex << std::setw(8) << std::setfill('0') << capture.entry_scale[entry] << "\n";
    }
}

void dumpPackedOperandN6(const std::string& name, const PackedOperand& operand) {
    std::ofstream codes(std::string(OUT_DIR) + "/" + name + "_codes.bin", std::ios::binary);
    std::ofstream scales(std::string(OUT_DIR) + "/" + name + "_scales.bin", std::ios::binary);
    for (const Block& block : operand.blocks) {
        codes.write(reinterpret_cast<const char*>(block.codes.data()), block.codes.size());
        scales.write(reinterpret_cast<const char*>(&block.scale), sizeof(block.scale));
    }
}
} // namespace

#ifndef ENCODER_FULL
int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string input_path = argc > 1 ? argv[1] : "data/kwt1_layer0_n6.bin";
    const std::string output_path = argc > 2 ? argv[2] : "results/encoder_n6/summary.json";
    if (const char* configured_out_dir = std::getenv("N6_OUT_DIR")) OUT_DIR = configured_out_dir;
    try {
        const std::map<std::string, Matrix> tensors = loadInputs(input_path);
        const Matrix& x = tensors.at("X"), &wq = tensors.at("Wq"), &wk = tensors.at("Wk");
        const Matrix& wv = tensors.at("Wv"), &wc = tensors.at("Wc"), &bc = tensors.at("bc");
        Hardware hw;
        std::vector<Interval> intervals;
        const PackedOperand x_mx = makeOfflineOperand(x, false, X_BASE);
        const PackedOperand wq_mx = makeOfflineOperand(wq, true, WQ_BASE);
        const PackedOperand wk_mx = makeOfflineOperand(wk, true, WK_BASE);
        const PackedOperand wv_mx = makeOfflineOperand(wv, true, WV_BASE);
        const PackedOperand wc_mx = makeOfflineOperand(wc, true, WC_BASE);
        std::array<uint32_t, 8> zero{};
        hw.initWrite(ZERO_FP32, zero); hw.initWrite(ZERO_FP32 + 64, zero, 1u);
        preloadOperand(hw, x_mx); preloadOperand(hw, wq_mx); preloadOperand(hw, wk_mx);
        preloadOperand(hw, wv_mx); preloadOperand(hw, wc_mx);
        initializeN6Inputs(hw, x, tensors.at("g1_q88"), tensors.at("be1_q88"), bc);

        Scheduler scheduler(hw);
        FillJob x_fill(hw, intervals), wq_fill(hw, intervals), wk_fill(hw, intervals), wv_fill(hw, intervals), wc_fill(hw, intervals);
        x_fill.configure("initial_X_to_AB0", x_mx, false, 0);
        wq_fill.configure("initial_Wq_to_WB0", wq_mx, true, 0);
        scheduler.activation_fill = &x_fill; scheduler.weight_fill = &wq_fill;
        scheduler.runUntil([&]() { return x_fill.done && wq_fill.done; });
        GenericWriteJob q_writer(hw, intervals), k_writer(hw, intervals), v_writer(hw, intervals);
        GenericWriteJob o_lo_writer(hw, intervals), o_hi_writer(hw, intervals);
        QuantJob q_quant(hw, intervals), k_quant(hw, intervals), v_quant(hw, intervals), a_lo_quant(hw, intervals), a_hi_quant(hw, intervals);
        GemmJob q_gemm(hw, intervals), k_gemm(hw, intervals), v_gemm(hw, intervals), qk_gemm(hw, intervals);
        GemmJob pv_lo_gemm(hw, intervals), pv_hi_gemm(hw, intervals), wc_gemm(hw, intervals);
        SoftmaxRtl softmax_rtl(hw, intervals);

        q_writer.configure("Q_streaming_writeback", Q_FP32, 99 * 64 * 4);
        q_gemm.configure("Q", 99, 64, 64, 0, 0, &q_writer, ROW_MAJOR);
        wk_fill.configure("Wk_to_WB1", wk_mx, true, 1);
        scheduler.gemm = &q_gemm; scheduler.writer = &q_writer; scheduler.quant = nullptr;
        scheduler.weight_fill = &wk_fill; scheduler.activation_fill = nullptr; scheduler.softmax = nullptr;
        scheduler.runUntil([&]() { return q_gemm.done && q_writer.done && wk_fill.done; });
        k_writer.configure("K_streaming_writeback", K_FP32, 99 * 64 * 4);
        k_gemm.configure("K", 99, 64, 64, 0, 1, &k_writer, ROW_MAJOR);
        q_quant.configure("Q", q_gemm.output, false, Q_FP32, &q_writer, false, 1);
        wv_fill.configure("Wv_to_WB0", wv_mx, true, 0);
        scheduler.gemm = &k_gemm; scheduler.writer = &k_writer; scheduler.quant = &q_quant; scheduler.weight_fill = &wv_fill;
        scheduler.runUntil([&]() { return k_gemm.done && k_writer.done && wv_fill.done && q_quant.done; });
        v_writer.configure("V_streaming_writeback", V_FP32, 4 * 64 * 128);
        v_gemm.configure("V", 99, 64, 64, 0, 0, &v_writer, V_KB_COL);
        k_quant.configure("K", k_gemm.output, false, K_FP32, &k_writer, true, 1);
        scheduler.gemm = &v_gemm; scheduler.writer = &v_writer; scheduler.quant = &k_quant; scheduler.weight_fill = nullptr;
        scheduler.runUntil([&]() { return v_gemm.done && v_writer.done && k_quant.done; });
        v_quant.configure("V", v_gemm.output, true, V_FP32, &v_writer, true, 0);
        qk_gemm.configure("QKt", 99, 99, 64, 1, 1, nullptr, ROW_MAJOR, &softmax_rtl);
        scheduler.gemm = &qk_gemm; scheduler.writer = nullptr; scheduler.quant = &v_quant; scheduler.softmax = &softmax_rtl;
        scheduler.runUntil([&]() { return qk_gemm.done && v_quant.done && softmax_rtl.done(); });
        // Optimization 2: stream A_lo/A_hi at four-row-group granularity.
        // QuantJob checks each group's required FP32 write position, so the
        // quantizer consumes completed groups while MXE produces later ones.
        o_lo_writer.configure("O_lo_streaming_writeback", O_LO_FP32, 64 * 64 * 4);
        pv_lo_gemm.configure("PV_lo", 64, 64, 99, 0, 0, &o_lo_writer, ROW_MAJOR);
        a_lo_quant.configure("A_lo", pv_lo_gemm.output, false, O_LO_FP32, &o_lo_writer, false, 1, 0, 0);
        scheduler.gemm = &pv_lo_gemm; scheduler.writer = &o_lo_writer; scheduler.quant = &a_lo_quant;
        scheduler.runUntil([&]() { return pv_lo_gemm.done && o_lo_writer.done && a_lo_quant.done && softmax_rtl.pHiReady(); });
        a_lo_quant.refreshExpected(pv_lo_gemm.output);
        a_lo_quant.validateExpected();

        o_hi_writer.configure("O_hi_streaming_writeback", O_HI_FP32, 35 * 64 * 4);
        pv_hi_gemm.configure("PV_hi", 35, 64, 99, 0, 0, &o_hi_writer, ROW_MAJOR, nullptr, 64);
        a_hi_quant.configure("A_hi", pv_hi_gemm.output, false, O_HI_FP32, &o_hi_writer, false, 1, 0, 32);
        scheduler.gemm = &pv_hi_gemm; scheduler.writer = &o_hi_writer;
        scheduler.softmax = nullptr; scheduler.quant = &a_hi_quant; scheduler.weight_fill = nullptr;
        scheduler.runUntil([&]() { return pv_hi_gemm.done && o_hi_writer.done; });

        // V remains live in WB0 until PV_hi completes. Start the Wc fill only
        // after that last use; it may still overlap the final A_hi quant drain.
        wc_fill.configure("Wc_to_WB0", wc_mx, true, 0);
        hw.dut->weight_reuse_buffer_bank = 1;
        scheduler.gemm = nullptr; scheduler.writer = nullptr;
        scheduler.quant = &a_hi_quant; scheduler.weight_fill = &wc_fill;
        scheduler.runUntil([&]() { return a_hi_quant.done && wc_fill.done; });
        a_hi_quant.refreshExpected(pv_hi_gemm.output);
        a_hi_quant.validateExpected();

        PackedOperand a_mx;
        a_mx.lines = 99; a_mx.k = 64; a_mx.kblocks = 2; a_mx.fill_block_count = 200;
        a_mx.blocks.resize(198);
        for (int row = 0; row < 99; ++row) for (int kb = 0; kb < 2; ++kb)
            a_mx.blocks[row * 2 + kb] = row < 64 ? a_lo_quant.result.at(row, kb) : a_hi_quant.result.at(row - 64, kb);
        dumpPackedOperandN6("a_mxfp8", a_mx); dumpPackedOperandN6("wc_mxfp8", wc_mx);

        if (!hw.dut->n6_start_ready) throw std::runtime_error("N6 stream not ready");
        hw.dut->n6_param_base = N6_PARAM_BASE; hw.dut->n6_x_base = N6_X_BASE; hw.dut->n6_start_valid = 1;
        const uint64_t n6_start = hw.cycles;
        const uint64_t n6_read_start = hw.read_bytes, n6_write_start = hw.write_bytes;
        scheduler.quant = nullptr; scheduler.weight_fill = nullptr; scheduler.gemm = nullptr; scheduler.writer = nullptr;
        scheduler.step(); hw.dut->n6_start_valid = 0;
        scheduler.runUntil([&]() { return hw.dut->n6_params_ready; });
        const uint64_t params_ready_cycle = hw.cycles;
        const uint64_t wc_read_start = hw.read_bytes, wc_write_start = hw.write_bytes;
        uint64_t parameter_reads_after_wc = 0, unexpected_n6_reads = 0;
        uint32_t max_read_bytes = 0, max_write_bytes = 0;
        N6Capture capture;
        bool done_seen = false;
        wc_gemm.configure("Wc", 99, 64, 64, 1, 0, nullptr, ROW_MAJOR);
        const uint64_t wc_start = hw.cycles;
        scheduler.gemm = &wc_gemm;
        scheduler.runUntil([&]() { return done_seen && !hw.dut->n6_busy && capture.entry_count == 50; }, [&]() {
            capture.process(hw);
            if (hw.dut->n6_done_valid) done_seen = true;
            if (hw.dut->n6_error_valid) {
                std::ostringstream message;
                message << "N6 stream/LN error at cycle " << hw.cycles << " acc=" << capture.acc_count
                        << " residual=" << capture.residual_count << " y=" << capture.y_count
                        << " entries=" << capture.entry_count << " credit=" << hw.dut->n6_dbg_credit_used
                        << " drops=" << hw.dut->n6_dbg_tile_drops;
                throw std::runtime_error(message.str());
            }
            if (hw.dut->dbg_mem_rd_valid && hw.dut->dbg_mem_rd_ready) {
                const uint32_t address = hw.dut->dbg_mem_rd_addr;
                max_read_bytes = std::max(max_read_bytes, 32u);
                if (address >= N6_PARAM_BASE && address < N6_PARAM_BASE + 384) ++parameter_reads_after_wc;
                if (address < N6_X_BASE || address >= N6_X_BASE + 400 * 32) ++unexpected_n6_reads;
            }
            if (hw.dut->dbg_mem_wr_valid && hw.dut->dbg_mem_wr_ready)
                max_write_bytes = std::max(max_write_bytes, static_cast<uint32_t>(__builtin_popcount(hw.dut->dbg_mem_wr_strb)));
        });
        capture.process(hw);
        if (hw.dut->n6_done_valid) done_seen = true;
        const uint64_t n6_done_cycle = hw.cycles;
        const uint64_t wc_cycles = wc_gemm.end_cycle - wc_start;
        const uint64_t n6_wc_drain_cycles = n6_done_cycle - wc_start;
        const uint64_t n6_total_cycles = n6_done_cycle - n6_start;
        dumpN6(capture);
        dumpTimeline(intervals, capture, n6_start, params_ready_cycle, wc_start,
                     wc_gemm.end_cycle, n6_done_cycle);

        bool seen_ok = true;
        for (bool value : capture.acc_seen) seen_ok = seen_ok && value;
        for (bool value : capture.residual_seen) seen_ok = seen_ok && value;
        for (bool value : capture.y_seen) seen_ok = seen_ok && value;
        for (bool value : capture.entry_seen) seen_ok = seen_ok && value;
        uint64_t y_errors = 0;
        for (int row = 0; row < 99; ++row) for (int col = 0; col < 64; ++col) y_errors += capture.y_error[row * 64 + col] != 0;
        const bool counts_ok = capture.acc_count == 400 && capture.residual_count == 800 && capture.y_count == 800 &&
            capture.entry_count == 50 && hw.dut->n6_dbg_acc_received == 400 && hw.dut->n6_dbg_x_lines == 400 &&
            hw.dut->n6_dbg_residual_beats == 800;
        const bool protocol_ok = seen_ok && counts_ok && done_seen && !hw.dut->n6_error_valid &&
            hw.dut->n6_dbg_tile_drops == 0 && y_errors == 0 && parameter_reads_after_wc == 0 && unexpected_n6_reads == 0;
        const bool bandwidth_ok = max_read_bytes <= 32 && max_write_bytes <= 32;
        const bool pass = protocol_ok && bandwidth_ok && wc_gemm.done;
        std::ofstream json(output_path);
        json << std::setprecision(12) << "{\n  \"status\":\"" << (pass ? "RTL_STREAM_PASS_PENDING_GOLDEN" : "FAIL") << "\",\n"
             << "  \"contract\":\"PV->A->Wc ACC65->Q8.8(SHIFT24)->bias+X->LN->signed MXFP8 Entry\",\n"
             << "  \"acc_tiles\":" << capture.acc_count << ",\"residual_beats\":" << capture.residual_count
             << ",\"y_beats\":" << capture.y_count << ",\"entries\":" << capture.entry_count
             << ",\"x_lines\":" << hw.dut->n6_dbg_x_lines << ",\"tile_drops\":" << hw.dut->n6_dbg_tile_drops
             << ",\"y_errors\":" << y_errors << ",\"protocol_ok\":" << protocol_ok << ",\n"
             << "  \"max_credit_used\":" << static_cast<unsigned>(hw.dut->n6_dbg_max_credit_used)
             << ",\"wc_credit_stalls\":" << wc_gemm.softmax_credit_stalls
             << ",\"max_group_entry_interval\":" << capture.max_group_interval << ",\n"
             << "  \"params_ready_cycle\":" << params_ready_cycle << ",\"wc_start_cycle\":" << wc_start
             << ",\"wc_end_cycle\":" << wc_gemm.end_cycle << ",\"n6_done_cycle\":" << n6_done_cycle
             << ",\"wc_cycles\":" << wc_cycles << ",\"n6_wc_and_drain_cycles\":" << n6_wc_drain_cycles
             << ",\"n6_total_cycles\":" << n6_total_cycles << ",\n"
             << "  \"wc_issue\":" << wc_gemm.stats.issue << ",\"wc_issue_utilization_during_wc\":" << static_cast<double>(wc_gemm.stats.issue)/wc_cycles
             << ",\"wc_mxe_issue_utilization_until_drain\":" << static_cast<double>(wc_gemm.stats.issue)/n6_wc_drain_cycles << ",\n"
             << "  \"n6_total_read_bytes\":" << hw.read_bytes-n6_read_start << ",\"n6_total_write_bytes\":" << hw.write_bytes-n6_write_start
             << ",\"wc_read_bytes\":" << hw.read_bytes-wc_read_start << ",\"wc_write_bytes\":" << hw.write_bytes-wc_write_start
             << ",\"max_shared_sram_read_bytes_per_cycle\":" << max_read_bytes
             << ",\"max_shared_sram_write_bytes_per_cycle\":" << max_write_bytes
             << ",\"parameter_reads_after_wc\":" << parameter_reads_after_wc
             << ",\"unexpected_shared_sram_reads_after_wc\":" << unexpected_n6_reads << "\n}\n";
        std::cout << "N6 acc/residual/Y/Entry=" << capture.acc_count << "/" << capture.residual_count << "/"
                  << capture.y_count << "/" << capture.entry_count << "; drops=" << hw.dut->n6_dbg_tile_drops
                  << "; credit(max/stalls)=" << static_cast<unsigned>(hw.dut->n6_dbg_max_credit_used) << "/" << wc_gemm.softmax_credit_stalls << "\n";
        std::cout << "N6 Wc/drain/total cycles=" << wc_cycles << "/" << n6_wc_drain_cycles << "/" << n6_total_cycles
                  << "; shared SRAM max R/W bytes per cycle=" << max_read_bytes << "/" << max_write_bytes << "\n";
        std::cout << "N6_RTL_STREAM_" << (pass ? "PASS_PENDING_GOLDEN" : "FAIL") << "\n";
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "N6_MODEL_ERROR: " << error.what() << "\n";
        return 1;
    }
}
#endif
