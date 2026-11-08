// Reuse the frozen Attention classes without duplicating their implementation.
#define main attention_original_main_unused
#include "../../attention_top/sim/src/attention_main.cpp"
#undef main

namespace {
const uint32_t WC_BASE = 0x1C000;
const uint32_t BIAS_BASE = 0x5F000;
const uint32_t RESIDUAL_BASE = 0x60000;
const uint32_t R1_BASE = 0x67000;
const char* OUT_DIR = "results/encoder_post_e1";

void initializeMatrix(Hardware& hw, uint32_t base, const Matrix& matrix) {
    const std::vector<uint8_t> bytes = matrixBytes(matrix);
    for (size_t offset = 0; offset < bytes.size(); offset += 32) {
        std::array<uint32_t, 8> words{};
        for (size_t i = 0; i < 32; ++i)
            words[i / 4] |= static_cast<uint32_t>(bytes[offset + i]) << ((i % 4) * 8);
        hw.initWrite(base + offset, words);
    }
}

struct R1Capture {
    Matrix bias_sum{99, 64}, final_fp32{99, 64};
    std::vector<uint16_t> fx16 = std::vector<uint16_t>(6336, 0);
    std::vector<uint8_t> error = std::vector<uint8_t>(6336, 0);
    std::array<bool, 792> seen{};
    uint64_t beats = 0;

    void process(Hardware& hw) {
        if (!hw.dut->e1_dbg_valid) return;
        const uint32_t tag = hw.dut->e1_dbg_tag;
        if (tag >= 792 || seen[tag]) throw std::runtime_error("E1 output tag duplicate/out of range");
        seen[tag] = true;
        const int row = tag / 8, pair = tag % 8;
        for (int lane = 0; lane < 8; ++lane) {
            const int col = pair * 8 + lane;
            const uint32_t first = hw.dut->e1_dbg_bias_sum[lane];
            const uint32_t final = hw.dut->e1_dbg_fp32[lane];
            const uint16_t fx = (hw.dut->e1_dbg_fx16[lane / 2] >> ((lane % 2) * 16)) & 0xFFFFu;
            bias_sum.at(row, col) = bitsFloat(first);
            final_fp32.at(row, col) = bitsFloat(final);
            fx16[row * 64 + col] = fx;
            error[row * 64 + col] = (hw.dut->e1_dbg_error >> (lane * 2)) & 3u;
        }
        ++beats;
    }
};

void dumpHex(const std::string& name, const Matrix& matrix) {
    std::ofstream output(std::string(OUT_DIR) + "/" + name + ".hex");
    for (float value : matrix.data) output << std::hex << std::setw(8) << std::setfill('0') << floatBits(value) << "\n";
}

void dumpFx(const R1Capture& capture) {
    std::ofstream fx(std::string(OUT_DIR) + "/r1_fx16.hex"), error(std::string(OUT_DIR) + "/r1_error.hex");
    for (size_t i = 0; i < capture.fx16.size(); ++i) {
        fx << std::hex << std::setw(4) << std::setfill('0') << capture.fx16[i] << "\n";
        error << static_cast<unsigned>(capture.error[i]) << "\n";
    }
}

void dumpPackedOperand(const std::string& name, const PackedOperand& operand) {
    std::ofstream codes(std::string(OUT_DIR) + "/" + name + "_codes.bin", std::ios::binary);
    std::ofstream scales(std::string(OUT_DIR) + "/" + name + "_scales.bin", std::ios::binary);
    for (const Block& block : operand.blocks) {
        codes.write(reinterpret_cast<const char*>(block.codes.data()), block.codes.size());
        scales.write(reinterpret_cast<const char*>(&block.scale), sizeof(block.scale));
    }
    if (!codes || !scales) throw std::runtime_error("Failed to dump packed MXFP8 operand " + name);
}

std::vector<uint8_t> r1Bytes(const R1Capture& capture) {
    std::vector<uint8_t> bytes(capture.fx16.size() * 2);
    for (size_t i = 0; i < capture.fx16.size(); ++i) {
        bytes[i * 2] = capture.fx16[i] & 0xFFu;
        bytes[i * 2 + 1] = capture.fx16[i] >> 8;
    }
    return bytes;
}
} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string input_path = argc > 1 ? argv[1] : "data/kwt1_layer0_e1.bin";
    const std::string output_path = argc > 2 ? argv[2] : "results/encoder_post_e1/summary.json";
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
        hw.initWrite(ZERO_FP32, zero);
        hw.initWrite(ZERO_FP32 + 64, zero, 1u);
        preloadOperand(hw, x_mx); preloadOperand(hw, wq_mx); preloadOperand(hw, wk_mx);
        preloadOperand(hw, wv_mx); preloadOperand(hw, wc_mx);
        initializeMatrix(hw, BIAS_BASE, bc); initializeMatrix(hw, RESIDUAL_BASE, x);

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

        o_lo_writer.configure("O_lo_streaming_writeback", O_LO_FP32, 64 * 64 * 4);
        pv_lo_gemm.configure("PV_lo", 64, 64, 99, 0, 0, &o_lo_writer, ROW_MAJOR);
        scheduler.gemm = &pv_lo_gemm; scheduler.writer = &o_lo_writer; scheduler.quant = nullptr;
        scheduler.runUntil([&]() { return pv_lo_gemm.done && o_lo_writer.done && softmax_rtl.pHiReady(); });

        o_hi_writer.configure("O_hi_streaming_writeback", O_HI_FP32, 35 * 64 * 4);
        pv_hi_gemm.configure("PV_hi", 35, 64, 99, 0, 0, &o_hi_writer, ROW_MAJOR, nullptr, 64);
        scheduler.gemm = &pv_hi_gemm; scheduler.writer = &o_hi_writer;
        scheduler.runUntil([&]() { return pv_hi_gemm.done && o_hi_writer.done; });

        // PV is complete; AB1 is free for A while Wc replaces V in WB0.
        a_lo_quant.configure("A_lo", pv_lo_gemm.output, false, O_LO_FP32, &o_lo_writer, false, 1, 0, 0);
        scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.softmax = nullptr;
        scheduler.quant = &a_lo_quant; scheduler.weight_fill = nullptr;
        scheduler.runUntil([&]() { return a_lo_quant.done; });
        a_lo_quant.validateExpected();

        a_hi_quant.configure("A_hi", pv_hi_gemm.output, false, O_HI_FP32, &o_hi_writer, false, 1, 0, 32);
        wc_fill.configure("Wc_to_WB0", wc_mx, true, 0);
        hw.dut->weight_reuse_buffer_bank = 1; // WB0 is inactive during its fill.
        scheduler.quant = &a_hi_quant; scheduler.weight_fill = &wc_fill;
        scheduler.runUntil([&]() { return a_hi_quant.done && wc_fill.done; });
        a_hi_quant.validateExpected();

        PackedOperand a_mx;
        a_mx.lines = 99; a_mx.k = 64; a_mx.kblocks = 2; a_mx.fill_block_count = 200;
        a_mx.blocks.resize(198);
        for (int row = 0; row < 99; ++row) for (int kb = 0; kb < 2; ++kb)
            a_mx.blocks[row * 2 + kb] = row < 64 ? a_lo_quant.result.at(row, kb) : a_hi_quant.result.at(row - 64, kb);
        const Matrix wc_reference = gemmPackedReference(a_mx, wc_mx, 99, 64, 64);
        dumpHex("wc_reference", wc_reference);
        dumpPackedOperand("a_mxfp8", a_mx);
        dumpPackedOperand("wc_mxfp8", wc_mx);

        if (!hw.dut->e1_start_ready) throw std::runtime_error("E1 stream not ready before Wc");
        hw.dut->e1_bias_base = BIAS_BASE; hw.dut->e1_residual_base = RESIDUAL_BASE;
        hw.dut->e1_dst_base = R1_BASE; hw.dut->e1_residual_fx16 = 0; hw.dut->e1_start_valid = 1;
        const uint64_t e1_start = hw.cycles;
        scheduler.quant = nullptr; scheduler.weight_fill = nullptr; scheduler.gemm = nullptr;
        scheduler.step();
        hw.dut->e1_start_valid = 0;
        R1Capture capture;
        wc_gemm.configure("Wc", 99, 64, 64, 1, 0, nullptr, ROW_MAJOR);
        scheduler.gemm = &wc_gemm;
        scheduler.runUntil([&]() { return wc_gemm.done && capture.beats == 792 && !hw.dut->e1_busy; }, [&]() {
            capture.process(hw);
            if (hw.dut->e1_error_valid) {
                std::ostringstream message;
                message << "E1 stream numeric/protocol/FIFO error at cycle " << hw.cycles
                        << " tag=" << hw.dut->e1_dbg_tag << " outputs=" << hw.dut->e1_dbg_output_count
                        << " tile_drops=" << hw.dut->e1_dbg_tile_drops
                        << " lane_errors=0x" << std::hex << hw.dut->e1_dbg_error;
                throw std::runtime_error(message.str());
            }
        });
        // The final scheduler callback has already sampled the last output.
        if (capture.beats != 792 || hw.dut->e1_dbg_output_count != 792 || hw.dut->e1_dbg_tile_drops != 0 ||
            hw.dut->e1_error_valid || hw.dut->e1_busy) {
            std::ostringstream message;
            message << "E1 final stream status/count mismatch: capture=" << capture.beats
                    << " outputs=" << hw.dut->e1_dbg_output_count
                    << " drops=" << hw.dut->e1_dbg_tile_drops
                    << " error=" << static_cast<unsigned>(hw.dut->e1_error_valid)
                    << " busy=" << static_cast<unsigned>(hw.dut->e1_busy)
                    << " tag=" << hw.dut->e1_dbg_tag;
            throw std::runtime_error(message.str());
        }
        const uint64_t e1_cycles = hw.cycles - e1_start;
        const std::vector<uint8_t> readback = hw.genericRead(R1_BASE, 12672);
        const bool readback_ok = readback == r1Bytes(capture);

        uint64_t wc_ideal_difference = 0, first_mismatch = 0, final_mismatch = 0, fx_mismatch = 0, error_count = 0;
        double wc_max_abs_error = 0.0, wc_mean_abs_error = 0.0, wc_error_l2 = 0.0, wc_reference_l2 = 0.0;
        for (int row = 0; row < 99; ++row) for (int col = 0; col < 64; ++col) {
            const size_t index = row * 64 + col;
            if (floatBits(wc_gemm.output.at(row, col)) != floatBits(wc_reference.at(row, col))) ++wc_ideal_difference;
            const double ideal_error = static_cast<double>(wc_gemm.output.at(row, col)) - wc_reference.at(row, col);
            wc_max_abs_error = std::max(wc_max_abs_error, std::fabs(ideal_error));
            wc_mean_abs_error += std::fabs(ideal_error);
            wc_error_l2 += ideal_error * ideal_error;
            wc_reference_l2 += static_cast<double>(wc_reference.at(row, col)) * wc_reference.at(row, col);
            const float first = bitsFloat(floatBits(wc_gemm.output.at(row, col))) + bc.at(0, col);
            const float final = first + x.at(row, col);
            if (floatBits(capture.bias_sum.at(row, col)) != floatBits(first)) ++first_mismatch;
            if (floatBits(capture.final_fp32.at(row, col)) != floatBits(final)) ++final_mismatch;
            const long rounded = std::lrint(static_cast<double>(final) * 2048.0);
            if (rounded < -32768 || rounded > 32767 || capture.fx16[index] != static_cast<uint16_t>(rounded)) ++fx_mismatch;
            if (capture.error[index]) ++error_count;
        }
        wc_mean_abs_error /= 6336.0;
        const double wc_relative_l2 = std::sqrt(wc_error_l2 / wc_reference_l2);
        dumpHex("wc_fp32", wc_gemm.output); dumpHex("r1_bias_sum", capture.bias_sum);
        dumpHex("r1_fp32", capture.final_fp32); dumpFx(capture);
        const bool pass = first_mismatch == 0 && final_mismatch == 0 &&
                          fx_mismatch == 0 && error_count == 0 && readback_ok;
        std::ofstream json(output_path);
        json << "{\n  \"status\":\"" << (pass ? "SYSTEM_PASS_PENDING_MXE_GOLDEN" : "FAIL") << "\",\n"
             << "  \"contract\":\"PV->A->Wc->RNE_FP32(bias)->RNE_FP32(residual)->S16.F11->shared SRAM\",\n"
             << "  \"a_real_blocks\":" << a_mx.blocks.size() << ",\"a_entries\":50,\n"
             << "  \"wc_elements\":6336,\"wc_ideal_double_bit_differences\":" << wc_ideal_difference
             << ",\"wc_ideal_max_abs_error\":" << std::setprecision(17) << wc_max_abs_error
             << ",\"wc_ideal_mean_abs_error\":" << wc_mean_abs_error << ",\"wc_ideal_relative_l2\":" << wc_relative_l2 << ",\n"
             << "  \"wc_bit_exact_acceptance\":\"independent_numeric_check.json\",\n"
             << "  \"r1_elements\":6336,\"r1_bias_sum_bit_mismatches\":" << first_mismatch
             << ",\"r1_fp32_bit_mismatches\":" << final_mismatch << ",\"r1_fx16_mismatches\":" << fx_mismatch
             << ",\"r1_error_count\":" << error_count << ",\"r1_dma_readback_bit_exact\":" << readback_ok << ",\n"
             << "  \"e1_wc_and_drain_cycles\":" << e1_cycles << ",\"e1_output_beats\":" << capture.beats
             << ",\"tile_drops\":" << hw.dut->e1_dbg_tile_drops << ",\"residual_format\":\"FP32\",\n"
             << "  \"residual_fifo_bytes\":512,\"bias_buffer_bytes\":256,\"tile_fifo_bytes\":2048\n}\n";
        std::cout << "E1 WC ideal-double differences=" << wc_ideal_difference
                  << " (bit-exact check is external); R1 first/final/fx/errors=" << first_mismatch
                  << "/" << final_mismatch << "/" << fx_mismatch << "/" << error_count
                  << "; readback=" << readback_ok << "; cycles=" << e1_cycles << "\n";
        std::cout << "E1_SYSTEM_VALIDATION_" << (pass ? "PASS_PENDING_MXE_GOLDEN" : "FAIL") << "\n";
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "E1_MODEL_ERROR: " << error.what() << "\n";
        return 1;
    }
}
