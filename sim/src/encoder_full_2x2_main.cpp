// Complete real-RTL KWT-1 Encoder regression for the 2 MXE x 2 lane engine.
// The host only supplies test vectors, descriptors and independent Golden dumps.
#include "encoder_n6_main.cpp"
#include "Vdma_parallel_top___024root.h"
#ifdef E203_PRELOAD_EXPORT
#include "e203_descriptor_export.hpp"
#endif

namespace {

const uint32_t W1_BASE = 0x6C000;
const uint32_t W2_BASE = 0x51000;
const uint32_t B1_FP32 = 0x7C000;
const uint32_t N6_PARAM2_BASE = 0x7D400;
const uint32_t X1_Y_BASE = 0x64200;
const uint32_t LN2_Y_BASE = 0x67400;
// LN Entries use two consecutive 128-byte source blocks per two-row Entry.
const uint32_t LN_ENTRY_BASE = 0x20000;
const uint32_t FFN1_Q88_SPILL_BASE = 0x20000;
// 400 Entries x 256 B = 0x19000 B, ending exactly at W2_BASE.
const uint32_t FFN1_G_SRAM_BASE = 0x38000;
const char* FULL_OUT_DIR = "results/encoder_full";
const int ROW_OFFSETS[7] = {0, 16, 32, 48, 64, 80, 96};
const int ROW_COUNTS[7] = {16, 16, 16, 16, 16, 16, 3};

std::string fullPath(const std::string& name) { return std::string(FULL_OUT_DIR) + "/" + name; }

void writeQ88Vector256(Hardware& hw, uint32_t base, const Matrix& values) {
    if (values.data.size() != 256) throw std::runtime_error("FFN1 bias must have 256 entries");
    for (int line = 0; line < 16; ++line) {
        std::array<uint32_t, 8> words{};
        for (int index = 0; index < 16; ++index) {
            const uint16_t code = static_cast<uint16_t>(q88Code(values.at(0, line * 16 + index)));
            words[index / 2] |= static_cast<uint32_t>(code) << ((index % 2) * 16);
        }
        hw.initWrite(base + line * 32, words);
    }
}

void dumpPacked(const std::string& name, const PackedOperand& operand) {
    std::ofstream codes(fullPath(name + "_codes.bin"), std::ios::binary);
    std::ofstream scales(fullPath(name + "_scales.bin"), std::ios::binary);
    for (const Block& block : operand.blocks) {
        codes.write(reinterpret_cast<const char*>(block.codes.data()), block.codes.size());
        scales.write(reinterpret_cast<const char*>(&block.scale), sizeof(block.scale));
    }
    if (!codes || !scales) throw std::runtime_error("failed packed dump: " + name);
}

void dumpQ88Full(const std::string& name, const std::vector<uint16_t>& values) {
    std::ofstream out(fullPath(name + ".hex"));
    for (uint16_t value : values) out << std::hex << std::setw(4) << std::setfill('0') << value << "\n";
}

void dumpN6Full(const std::string& prefix, const N6Capture& capture) {
    std::ofstream raw(fullPath(prefix + "_acc65_raw.hex"));
    for (size_t i = 0; i < capture.raw.size(); ++i)
        raw << std::hex << static_cast<unsigned>(capture.raw_sign[i])
            << std::setw(16) << std::setfill('0') << capture.raw[i] << "\n";
    dumpQ88Full(prefix + "_awc_q88", capture.awc);
    dumpQ88Full(prefix + "_residual_q88", capture.residual);
    dumpQ88Full(prefix + "_y_q88", capture.y);
    std::ofstream error(fullPath(prefix + "_y_error.hex"));
    for (uint8_t value : capture.y_error) error << static_cast<unsigned>(value) << "\n";
    std::ofstream data(fullPath(prefix + "_entry_data.hex")), scale(fullPath(prefix + "_entry_scale.hex"));
    for (int entry = 0; entry < 100; ++entry) {
        for (int word = 15; word >= 0; --word)
            data << std::hex << std::setw(8) << std::setfill('0') << capture.entry_data[entry][word];
        data << "\n";
        scale << std::hex << std::setw(8) << std::setfill('0') << capture.entry_scale[entry] << "\n";
    }
}

PackedOperand entriesToOperand(const N6Capture& capture) {
    PackedOperand result;
    result.lines = 99;
    result.k = 64;
    result.kblocks = 2;
    result.base = LN_ENTRY_BASE;
    // Each 160-byte SRAM slot holds one block; two slots form one AB Entry.
    result.fill_block_count = 200;
    result.blocks.resize(99 * 2);
    for (int entry = 0; entry < 100; ++entry) {
        const int rg = entry / 2, kb = entry % 2;
        for (int lane = 0; lane < 2; ++lane) {
            const int row = rg * 2 + lane;
            if (row >= 99) continue;
            Block block;
            block.scale = (capture.entry_scale[entry] >> (lane * 8)) & 0xFFu;
            for (int e = 0; e < 32; ++e) {
                const int index = lane * 32 + e;
                block.codes[e] = (capture.entry_data[entry][index / 4] >> ((index % 4) * 8)) & 0xFFu;
            }
            result.blocks[row * 2 + kb] = block;
        }
    }
    return result;
}

void checkN6Protocol(const N6Capture& capture, const std::string& name) {
    bool seen_ok = true;
    for (bool value : capture.acc_seen) seen_ok = seen_ok && value;
    for (bool value : capture.residual_seen) seen_ok = seen_ok && value;
    for (bool value : capture.y_seen) seen_ok = seen_ok && value;
    for (bool value : capture.entry_seen) seen_ok = seen_ok && value;
    if (!seen_ok || capture.acc_count != 1600 || capture.residual_count != 1600 ||
        capture.y_count != 1600 || capture.entry_count != 100)
        throw std::runtime_error(name + " N6 count/coverage mismatch");
}

[[noreturn]] void throwFullN6Error(Hardware& hw, const std::string& stage) {
    std::ostringstream message;
    message << stage << " at cycle " << hw.cycles
            << " acc=" << hw.dut->n6_dbg_acc_received
            << " x_lines=" << hw.dut->n6_dbg_x_lines
            << " residual=" << hw.dut->n6_dbg_residual_beats
            << " credit=" << static_cast<unsigned>(hw.dut->n6_dbg_credit_used)
            << " max_credit=" << static_cast<unsigned>(hw.dut->n6_dbg_max_credit_used)
            << " drops=" << hw.dut->n6_dbg_tile_drops
            << " y_writes=" << hw.dut->n6_wb_y_writes
            << " entry_writes=" << hw.dut->n6_wb_entry_writes
            << " stream_error=" << static_cast<unsigned>(hw.dut->n6_dbg_stream_error)
            << " ln_error=" << static_cast<unsigned>(hw.dut->n6_dbg_ln_protocol_error)
            << " wb_error=" << static_cast<unsigned>(hw.dut->n6_wb_protocol_error);
    throw std::runtime_error(message.str());
}

PackedOperand sourceWindow(const PackedOperand& source, uint32_t base, size_t entries) {
    PackedOperand result = source;
    result.base = base;
    result.fill_block_count = entries;
    return result;
}

class RtlGeluCapture {
public:
    explicit RtlGeluCapture(Hardware& hw) : hw_(hw) {}

    void configure(PackedOperand& destination, int row_offset, int column_half, int rows) {
        destination_ = &destination;
        row_offset_ = row_offset;
        column_half_ = column_half;
        rows_ = rows;
        row_groups_ = (rows + 1) / 2;
        expected_entries_ = row_groups_ * 4;
        entry_count_ = gelu_count_ = raw_tile_count_ = 0;
        sram_beat_ = 0;
        pending_block_ = Block{};
        raw_.assign(static_cast<size_t>(expected_entries_) * 64, 0);
        raw_sign_.assign(raw_.size(), 0);
        activated_.assign(raw_.size(), 0);
    }

    void process() {
        if (hw_.dut->dbg_mxe_acc65_valid) {
            if (raw_tile_count_ >= expected_entries_ * 16)
                throw std::runtime_error("RTL GELU received too many ACC65 tiles");
            for (int lane = 0; lane < 4; ++lane) {
                const size_t index = static_cast<size_t>(raw_tile_count_) * 4 + lane;
                const int bit = lane * 65;
                const uint64_t low = wideWord(hw_.dut->dbg_mxe_acc65_sum.data(), bit);
                const uint64_t high = wideWord(hw_.dut->dbg_mxe_acc65_sum.data(), bit + 32);
                raw_[index] = low | (high << 32);
                raw_sign_[index] = wideWord(hw_.dut->dbg_mxe_acc65_sum.data(), bit + 64) & 1u;
            }
            ++raw_tile_count_;
        }
        if (hw_.dut->ffn1_dbg_gelu_accept) {
            const int expected_group = row_offset_ / 2 + gelu_count_ / 64;
            const int expected_pair = gelu_count_ % 64;
            if (hw_.dut->ffn1_dbg_gelu_row_group != expected_group ||
                hw_.dut->ffn1_dbg_gelu_pair_index != expected_pair)
                throw std::runtime_error("RTL GELU vector metadata/order mismatch");
            for (int lane = 0; lane < 4; ++lane)
                activated_[static_cast<size_t>(gelu_count_) * 4 + lane] =
                    (hw_.dut->ffn1_dbg_gelu_data >> (lane * 16)) & 0xFFFFu;
            ++gelu_count_;
        }
        processSramFill();
    }

    bool done() const {
        return entry_count_ == expected_entries_ && gelu_count_ == expected_entries_ * 16 &&
               raw_tile_count_ == expected_entries_ * 16;
    }

    void dumpRaw(const std::string& name) const {
        std::ofstream out(fullPath(name + ".hex"));
        for (size_t index = 0; index < raw_.size(); ++index)
            out << static_cast<unsigned>(raw_sign_[index]) << std::hex
                << std::setw(16) << std::setfill('0') << raw_[index] << "\n";
        std::ofstream activated(fullPath(name + "_activated.hex"));
        for (uint16_t value : activated_)
            activated << std::hex << std::setw(4) << std::setfill('0') << value << "\n";
    }

private:
    void processSramFill() {
        if (!hw_.mem_wr_accepted) return;
        const int local = entry_count_;
        const int global_entry = column_half_ * 4 +
            (row_offset_ / 2 + local / 4) * 8 + local % 4;
        const int lane = sram_beat_ / 2;
        const bool scale_phase = (sram_beat_ & 1) != 0;
        const uint32_t expected_addr = FFN1_G_SRAM_BASE +
            static_cast<uint32_t>(global_entry) * 256 + static_cast<uint32_t>(lane) * 128 +
            (scale_phase ? 64 : 0);
        if (hw_.mem_wr_addr != expected_addr) {
            // The FFN task also writes its Q8.8 spill; ignore only that region.
            if (hw_.mem_wr_addr >= FFN1_Q88_SPILL_BASE && hw_.mem_wr_addr < FFN1_Q88_SPILL_BASE + 0x4000)
                return;
            std::ostringstream message;
            message << "unexpected SRAM write during FFN1: actual=0x" << std::hex << hw_.mem_wr_addr
                    << " expected=0x" << expected_addr;
            throw std::runtime_error(message.str());
        }
        const uint32_t expected_strb = scale_phase ? 1u : 0xFFFFFFFFu;
        if (hw_.mem_wr_strb != expected_strb)
            throw std::runtime_error("RTL GELU SRAM Entry strobe mismatch");
        if (!scale_phase) {
            for (int element = 0; element < 32; ++element)
                pending_block_.codes[element] =
                    (hw_.mem_wr_data[element / 4] >> ((element % 4) * 8)) & 0xFFu;
        } else {
            pending_block_.scale = hw_.mem_wr_data[0] & 0xFFu;
            const int row = row_offset_ + (local / 4) * 2 + lane;
            const int kb = column_half_ * 4 + local % 4;
            if (row < 99) destination_->blocks[row * 8 + kb] = pending_block_;
        }
        ++sram_beat_;
        if (sram_beat_ == 4) {
            sram_beat_ = 0;
            ++entry_count_;
        }
    }

    Hardware& hw_;
    PackedOperand* destination_ = nullptr;
    int row_offset_ = 0, column_half_ = 0, rows_ = 0, row_groups_ = 0;
    int expected_entries_ = 0, entry_count_ = 0, gelu_count_ = 0, raw_tile_count_ = 0;
    int sram_beat_ = 0;
    Block pending_block_{};
    std::vector<uint64_t> raw_;
    std::vector<uint8_t> raw_sign_;
    std::vector<uint16_t> activated_;
};

void clearScheduler(Scheduler& scheduler) {
    scheduler.gemm = nullptr;
    scheduler.writer = nullptr;
    scheduler.quant = nullptr;
    scheduler.weight_fill = nullptr;
    scheduler.activation_fill = nullptr;
    scheduler.softmax = nullptr;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string input_path = argc > 1 ? argv[1] : "data/kwt1_layer0_full.bin";
    const std::string output_path = argc > 2 ? argv[2] : "results/encoder_full/summary.json";
    if (const char* configured = std::getenv("FULL_OUT_DIR")) FULL_OUT_DIR = configured;
    try {
        const std::map<std::string, Matrix> tensors = loadInputs(input_path);
        const Matrix& x = tensors.at("X"), &wq = tensors.at("Wq"), &wk = tensors.at("Wk");
        const Matrix& wv = tensors.at("Wv"), &wc = tensors.at("Wc"), &bc = tensors.at("bc");
        Hardware hw;
        hw.dut->ffn1_spill_base = FFN1_Q88_SPILL_BASE;
        hw.dut->ffn1_g_sram_mode = 1;
        hw.dut->ffn1_g_sram_base = FFN1_G_SRAM_BASE;
        hw.dut->ffn1_fill_enable = 0;
        hw.dut->softmax_dst_bank = 0;

        std::vector<Interval> intervals;
        const PackedOperand x_mx = makeOfflineOperand(x, false, X_BASE);
        const PackedOperand wq_mx = makeOfflineOperand(wq, true, WQ_BASE);
        const PackedOperand wk_mx = makeOfflineOperand(wk, true, WK_BASE);
        const PackedOperand wv_mx = makeOfflineOperand(wv, true, WV_BASE);
        const PackedOperand wc_mx = makeOfflineOperand(wc, true, WC_BASE);
        const PackedOperand w1_mx = makeOfflineOperand(tensors.at("W1"), true, W1_BASE);
        const PackedOperand w2_mx = makeOfflineOperand(tensors.at("W2"), true, W2_BASE);
        std::array<uint32_t, 8> zero{};
        hw.initWrite(ZERO_FP32, zero);
        hw.initWrite(ZERO_FP32 + 64, zero, 1u);
        preloadOperand(hw, x_mx);
        preloadOperand(hw, wq_mx);
        preloadOperand(hw, wk_mx);
        preloadOperand(hw, wv_mx);
        preloadOperand(hw, wc_mx);
        preloadOperand(hw, w1_mx);
        preloadOperand(hw, w2_mx);
        initializeN6Inputs(hw, x, tensors.at("g1_q88"), tensors.at("be1_q88"), bc);
        writeQ88Words(hw, N6_PARAM2_BASE, tensors.at("g2_q88"));
        writeQ88Words(hw, N6_PARAM2_BASE + 128, tensors.at("be2_q88"));
        writeQ88Words(hw, N6_PARAM2_BASE + 256, tensors.at("b2_q88"));
        writeQ88Vector256(hw, B1_FP32, tensors.at("b1"));

#ifdef E203_PRELOAD_EXPORT
        e203_export::exportImage(hw, FULL_OUT_DIR);
        std::cout << "E203_PRELOAD_EXPORT_PASS writes=" << hw.e203_init_records.size() << "\n";
        return 0;
#endif

        Scheduler scheduler(hw);
        FillJob x_fill(hw, intervals), wq_fill(hw, intervals), wk_fill(hw, intervals);
        FillJob wv_fill(hw, intervals), wc_fill(hw, intervals);
        x_fill.configure("initial_X_to_AB0", x_mx, false, 0);
        wq_fill.configure("initial_Wq_to_WB0", wq_mx, true, 0);
        scheduler.activation_fill = &x_fill;
        scheduler.weight_fill = &wq_fill;
        const uint64_t initial_x_wq_start = hw.cycles;
        scheduler.runUntil([&]() { return x_fill.done && wq_fill.done; });
        const uint64_t core_start = hw.cycles;
        const uint64_t core_read_start = hw.read_bytes, core_write_start = hw.write_bytes;

        GenericWriteJob q_writer(hw, intervals), k_writer(hw, intervals), v_writer(hw, intervals);
        GenericWriteJob o_lo_writer(hw, intervals), o_hi_writer(hw, intervals);
        QuantJob q_quant(hw, intervals), k_quant(hw, intervals), v_quant(hw, intervals);
        QuantJob a_lo_quant(hw, intervals), a_hi_quant(hw, intervals);
        GemmJob q_gemm(hw, intervals), k_gemm(hw, intervals), v_gemm(hw, intervals);
        GemmJob qk_lo(hw, intervals), qk_hi(hw, intervals), pv_lo(hw, intervals), pv_hi(hw, intervals);
        SoftmaxRtl softmax_rtl(hw, intervals);

        q_writer.configure("Q_streaming_writeback", Q_FP32, 99 * 64 * 4);
        q_gemm.configure("Q", 99, 64, 64, 0, 0, &q_writer, ROW_MAJOR);
        wk_fill.configure("Wk_to_WB1", wk_mx, true, 1);
        scheduler.gemm = &q_gemm; scheduler.writer = &q_writer; scheduler.weight_fill = &wk_fill;
        scheduler.runUntil([&]() { return q_gemm.done && q_writer.done && wk_fill.done; });

        k_writer.configure("K_streaming_writeback", K_FP32, 99 * 64 * 4);
        k_gemm.configure("K", 99, 64, 64, 0, 1, &k_writer, ROW_MAJOR);
        q_quant.configure("Q", q_gemm.output, false, Q_FP32, &q_writer, false, 1);
        wv_fill.configure("Wv_to_WB0", wv_mx, true, 0);
        scheduler.gemm = &k_gemm; scheduler.writer = &k_writer; scheduler.quant = &q_quant;
        scheduler.weight_fill = &wv_fill;
        scheduler.runUntil([&]() { return k_gemm.done && k_writer.done && wv_fill.done && q_quant.done; });

        v_writer.configure("V_streaming_writeback", V_FP32, 4 * 64 * 128);
        v_gemm.configure("V", 99, 64, 64, 0, 0, &v_writer, V_KB_COL);
        k_quant.configure("K", k_gemm.output, false, K_FP32, &k_writer, true, 1);
        scheduler.gemm = &v_gemm; scheduler.writer = &v_writer; scheduler.quant = &k_quant;
        scheduler.weight_fill = nullptr;
        scheduler.runUntil([&]() { return v_gemm.done && v_writer.done && k_quant.done; });

        v_quant.configure("V", v_gemm.output, true, V_FP32, &v_writer, true, 0);
        qk_lo.configure("QK_lo", 64, 99, 64, 1, 1, nullptr, ROW_MAJOR, &softmax_rtl);
        scheduler.gemm = &qk_lo; scheduler.writer = nullptr; scheduler.quant = &v_quant;
        scheduler.softmax = &softmax_rtl;
        scheduler.runUntil([&]() { return qk_lo.done && v_quant.done && softmax_rtl.pLoReady(); });

        // Consume P_lo before QK_hi reuses physical P Entries 0..71.
        o_lo_writer.configure("O_lo_streaming_writeback", O_LO_FP32, 64 * 64 * 4);
        pv_lo.configure("PV_lo", 64, 64, 99, 0, 0, &o_lo_writer, ROW_MAJOR);
        scheduler.gemm = &pv_lo; scheduler.writer = &o_lo_writer; scheduler.quant = nullptr;
        scheduler.runUntil([&]() { return pv_lo.done && o_lo_writer.done; });

        qk_hi.configure("QK_hi", 35, 99, 64, 1, 1, nullptr, ROW_MAJOR,
                        &softmax_rtl, 64, 32);
        scheduler.gemm = &qk_hi; scheduler.writer = nullptr; scheduler.softmax = &softmax_rtl;
        scheduler.runUntil([&]() { return qk_hi.done && softmax_rtl.pHiReady(); });

        // Q has retired from AB1.  Stream A_lo there while PV_hi consumes P_hi.
        o_hi_writer.configure("O_hi_streaming_writeback", O_HI_FP32, 35 * 64 * 4);
        pv_hi.configure("PV_hi", 35, 64, 99, 0, 0, &o_hi_writer, ROW_MAJOR, nullptr, 0, 32);
        a_lo_quant.configure("A_lo", pv_lo.output, false, O_LO_FP32, &o_lo_writer, false, 1);
        wc_fill.configure("Wc_to_WB1", wc_mx, true, 1);
        scheduler.gemm = &pv_hi; scheduler.writer = &o_hi_writer; scheduler.quant = &a_lo_quant;
        scheduler.weight_fill = &wc_fill; scheduler.softmax = nullptr;
        scheduler.runUntil([&]() {
            return pv_hi.done && o_hi_writer.done && a_lo_quant.done && wc_fill.done;
        });
        a_lo_quant.refreshExpected(pv_lo.output);
        a_lo_quant.validateExpected();
        q_quant.refreshExpected(q_gemm.output); q_quant.validateExpected();
        k_quant.refreshExpected(k_gemm.output); k_quant.validateExpected();
        v_quant.refreshExpected(v_gemm.output); v_quant.validateExpected();

        dumpPacked("q_mxfp8", q_quant.result);
        dumpPacked("k_mxfp8", k_quant.result);
        dumpPacked("v_mxfp8", v_quant.result);
        dumpPacked("wc_mxfp8", wc_mx);
        softmax_rtl.dumpEntries(fullPath("p_entries.bin"));
        {
            std::ofstream q(fullPath("q_fp32.bin"), std::ios::binary);
            std::ofstream k(fullPath("k_fp32.bin"), std::ios::binary);
            std::ofstream v(fullPath("v_fp32.bin"), std::ios::binary);
            q.write(reinterpret_cast<const char*>(q_writer.bytes.data()), q_writer.bytes.size());
            k.write(reinterpret_cast<const char*>(k_writer.bytes.data()), k_writer.bytes.size());
            v.write(reinterpret_cast<const char*>(v_writer.bytes.data()), v_writer.bytes.size());
        }
        {
            std::ofstream lo(fullPath("pv_lo_fp32.bin"), std::ios::binary);
            std::ofstream hi(fullPath("pv_hi_fp32.bin"), std::ios::binary);
            lo.write(reinterpret_cast<const char*>(o_lo_writer.bytes.data()), o_lo_writer.bytes.size());
            hi.write(reinterpret_cast<const char*>(o_hi_writer.bytes.data()), o_hi_writer.bytes.size());
        }

        // LN1 Entries go to SRAM because Wc_hi reads AB0 while LN1 is draining.
        hw.dut->n6_param_base = N6_PARAM_BASE;
        hw.dut->n6_x_base = N6_X_BASE;
        hw.dut->n6_y_dst_base = X1_Y_BASE;
        hw.dut->n6_entry_dst_base = LN_ENTRY_BASE;
        hw.dut->n6_entry_to_sram = 1;
        hw.dut->n6_dst_bank = 0;
        hw.dut->n6_start_valid = 1;
        const uint64_t ln1_start = hw.cycles;
        clearScheduler(scheduler);
        scheduler.step();
        hw.dut->n6_start_valid = 0;
        scheduler.runUntil([&]() { return hw.dut->n6_params_ready; });

        N6Capture ln1;
        bool ln1_done = false;
        GemmJob wc_lo(hw, intervals), wc_hi(hw, intervals);
        a_hi_quant.configure("A_hi", pv_hi.output, false, O_HI_FP32, &o_hi_writer, false, 0);
        wc_lo.configure("Wc_lo", 64, 64, 64, 1, 1, nullptr, ROW_MAJOR);
        scheduler.gemm = &wc_lo; scheduler.quant = &a_hi_quant;
        scheduler.runUntil([&]() { return wc_lo.done && a_hi_quant.done; }, [&]() {
            ln1.process(hw);
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "Wc_lo/LN1 error");
        });
        a_hi_quant.refreshExpected(pv_hi.output);
        a_hi_quant.validateExpected();
        wc_hi.configure("Wc_hi", 35, 64, 64, 0, 1, nullptr, ROW_MAJOR, nullptr, 0, 32);
        scheduler.gemm = &wc_hi; scheduler.quant = nullptr;
        scheduler.runUntil([&]() {
            return ln1_done && !hw.dut->n6_busy && ln1.entry_count == 100 &&
                   hw.dut->n6_wb_y_writes == 400 && hw.dut->n6_wb_entry_writes == 100;
        }, [&]() {
            ln1.process(hw);
            if (hw.dut->n6_done_valid) ln1_done = true;
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "Wc_hi/LN1 error");
        });
        checkN6Protocol(ln1, "LN1");
        const uint64_t ln1_done_cycle = hw.cycles;
        dumpN6Full("ln1", ln1);
        const PackedOperand x1_mx = entriesToOperand(ln1);
        dumpPacked("x1_mxfp8", x1_mx);
        PackedOperand a_mx;
        a_mx.lines = 99; a_mx.k = 64; a_mx.kblocks = 2; a_mx.blocks.resize(99 * 2);
        for (int row = 0; row < 99; ++row) for (int kb = 0; kb < 2; ++kb)
            a_mx.blocks[row * 2 + kb] = row < 64 ? a_lo_quant.result.at(row, kb)
                                                 : a_hi_quant.result.at(row - 64, kb);
        dumpPacked("a_mxfp8", a_mx);
        dumpPacked("w1_mxfp8", w1_mx);
        dumpPacked("w2_mxfp8", w2_mx);

        // Load X1 from its compact SRAM Entry layout and the first W1 column half.
        FillJob x1_fill(hw, intervals), w1_lo_fill(hw, intervals), w1_hi_fill(hw, intervals);
        const PackedOperand w1_lo = sourceWindow(w1_mx, W1_BASE, 256);
        const PackedOperand w1_hi = sourceWindow(w1_mx, W1_BASE + 256 * 128, 256);
        x1_fill.configure("X1_LN_SRAM_to_AB0", x1_mx, false, 0, 0, 128);
        w1_lo_fill.configure("W1_lo_to_WB0", w1_lo, true, 0);
        clearScheduler(scheduler);
        hw.dut->activation_reuse_buffer_bank = 1;
        scheduler.activation_fill = &x1_fill; scheduler.weight_fill = &w1_lo_fill;
        std::ofstream x1_fill_trace(fullPath("x1_ab0_fill.hex"));
        std::ofstream w1_fill_trace(fullPath("w1_wb0_fill.hex"));
        scheduler.runUntil([&]() { return x1_fill.done && w1_lo_fill.done; }, [&]() {
            const auto* root = hw.dut->rootp;
            if (root->dma_parallel_top__DOT__activation_adapter_fill_valid) {
                x1_fill_trace << static_cast<unsigned>(root->dma_parallel_top__DOT__activation_adapter_fill_entry)
                              << " " << std::hex << root->dma_parallel_top__DOT__activation_adapter_fill_scale;
                for (int word = 0; word < 16; ++word)
                    x1_fill_trace << " " << root->dma_parallel_top__DOT__activation_adapter_fill_data[word];
                x1_fill_trace << "\n";
            }
            if (root->dma_parallel_top__DOT__weight_adapter_fill_valid) {
                w1_fill_trace << static_cast<unsigned>(root->dma_parallel_top__DOT__weight_adapter_fill_entry)
                              << " " << std::hex << root->dma_parallel_top__DOT__weight_adapter_fill_scale;
                for (int word = 0; word < 16; ++word)
                    w1_fill_trace << " " << root->dma_parallel_top__DOT__weight_adapter_fill_data[word];
                w1_fill_trace << "\n";
            }
        });

        PackedOperand g_mx;
        g_mx.lines = 99; g_mx.k = 256; g_mx.kblocks = 8;
        g_mx.base = FFN1_G_SRAM_BASE; g_mx.fill_block_count = 400;
        g_mx.blocks.resize(99 * 8);
        RtlGeluCapture gelu_capture(hw);
        hw.compact_g_layout = true;
        std::vector<uint64_t> ffn1_task_cycles;
        w1_hi_fill.configure("W1_hi_to_WB1", w1_hi, true, 1);
        bool w1_hi_needed = true;
        for (int column_half = 0; column_half < 2; ++column_half) {
            for (int block = 0; block < 7; ++block) {
                const int row_offset = ROW_OFFSETS[block], rows = ROW_COUNTS[block];
                GemmJob gemm(hw, intervals);
                const std::string tag = "c" + std::to_string(column_half) + "_r" + std::to_string(row_offset);
                const uint64_t task_start = hw.cycles;
                gemm.configure("FFN1_" + tag, rows, 128, 64, 0, column_half, nullptr,
                               ROW_MAJOR, nullptr, row_offset, row_offset / 2);
                gelu_capture.configure(g_mx, row_offset, column_half, rows);
                clearScheduler(scheduler);
                scheduler.gemm = &gemm;
                if (w1_hi_needed) scheduler.weight_fill = &w1_hi_fill;
                hw.dut->ffn1_bias_base = B1_FP32 + column_half * 256;
                hw.dut->ffn1_g_sram_mode = 1;
                hw.dut->ffn1_g_sram_base = FFN1_G_SRAM_BASE;
                hw.dut->ffn1_row_group_base = row_offset / 2;
                hw.dut->ffn1_col_tile_count = 64;
                hw.dut->ffn1_sram_entry_base = column_half * 4;
                hw.dut->ffn1_entry_count = ((rows + 1) / 2) * 4;
                hw.dut->ffn1_fill_enable = 0;
                hw.dut->ffn1_start_valid = 1;
                scheduler.step();
                hw.dut->ffn1_start_valid = 0;
                bool chain_done = false;
                scheduler.runUntil([&]() {
                    return gemm.done && gelu_capture.done() && chain_done &&
                           (!w1_hi_needed || w1_hi_fill.done);
                }, [&]() {
                    gelu_capture.process();
                    if (hw.dut->ffn1_done_valid) chain_done = true;
                    if (hw.dut->ffn1_error_valid) {
                        gelu_capture.dumpRaw("ffn1_rtl_raw_" + tag + "_error");
                        const auto* root = hw.dut->rootp;
                        std::ofstream spill(fullPath("ffn1_spill_" + tag + "_error.txt"));
                        spill << "read_group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__read_group)
                              << " read_req_count=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__read_req_count)
                              << " read_resp_count=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__read_resp_count)
                              << " core_accept_count=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__core_accept_count)
                              << " rd_ptr=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_rd_ptr)
                              << " wr_ptr=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_wr_ptr)
                              << " count=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_count)
                              << " unpack_valid=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__unpack_valid)
                              << " unpack_index=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__unpack_index)
                              << " unpack_group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__unpack_group)
                              << " unpack_col_base=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__unpack_col_base) << "\n";
                        spill << "stats_error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__core__DOT__stats_protocol_error)
                              << " rsqrt_error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__core__DOT__rsqrt_protocol_error)
                              << " scheduler_error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__core__DOT__scheduler_protocol_error)
                              << " block_error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__block_protocol_error)
                              << " entry_error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_protocol_error)
                              << " expected_pair=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__block_buffer__DOT__expected_pair_index)
                              << " running_group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__block_buffer__DOT__running_row_group)
                              << " expected_group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__expected_group)
                              << " expected_block=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__expected_block)
                              << " expected_valid=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__expected_valid)
                              << " work_group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__work_group)
                              << " work_block=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__work_block)
                              << " work_last=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_n6_ln__DOT__entry_packer__DOT__work_last) << "\n";
                        for (int slot = 0; slot < 8; ++slot) {
                            spill << "fifo[" << slot << "] data=" << std::hex
                                  << root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_data[slot]
                                  << " error=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_error[slot])
                                  << " group=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_group[slot])
                                  << " col=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_col[slot])
                                  << " row_valid=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_row_valid[slot])
                                  << " col_valid=" << static_cast<unsigned>(root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_col_valid[slot]) << "\n";
                        }
                        spill.close();
                        std::ostringstream message;
                        message << "FFN1 " << tag << " error at cycle " << hw.cycles
                                << " output_count=" << hw.dut->ffn1_dbg_output_count
                                << " tile_drops=" << hw.dut->ffn1_dbg_tile_drops
                                << " chain_error=" << static_cast<unsigned>(hw.dut->ffn1_dbg_chain_error)
                                << " spill_dump=" << fullPath("ffn1_spill_" + tag + "_error.txt");
                        throw std::runtime_error(message.str());
                    }
                });
                if (hw.dut->ffn1_dbg_output_count != static_cast<uint32_t>(((rows + 1) / 2) * 4) ||
                    hw.dut->ffn1_dbg_tile_drops != 0)
                    throw std::runtime_error("FFN1 " + tag + " count/drop mismatch");
                gelu_capture.dumpRaw("ffn1_rtl_raw_" + tag);
                intervals.push_back(Interval{"FFN1_GELU_" + tag, "gelu_rtl", task_start, hw.cycles});
                ffn1_task_cycles.push_back(hw.cycles - task_start);
                w1_hi_needed = false;
            }
        }
        dumpPacked("g_mxfp8", g_mx);
        const uint64_t ffn1_done_cycle = hw.cycles;

        // LN2 remains one N6 session across all row/column tasks.
        hw.dut->n6_param_base = N6_PARAM2_BASE;
        hw.dut->n6_x_base = X1_Y_BASE;
        hw.dut->n6_y_dst_base = LN2_Y_BASE;
        hw.dut->n6_entry_dst_base = LN_ENTRY_BASE;
        hw.dut->n6_entry_to_sram = 1;
        hw.dut->n6_dst_bank = 0;
        hw.dut->n6_start_valid = 1;
        const uint64_t ln2_start = hw.cycles;
        clearScheduler(scheduler);
        scheduler.step();
        hw.dut->n6_start_valid = 0;
        scheduler.runUntil([&]() { return hw.dut->n6_params_ready; });
        N6Capture ln2;
        bool ln2_done = false, ffn2_all_done = true;
        uint64_t ffn2_issue_total = 0, ffn2_stall_total = 0;

        FillJob g_fill(hw, intervals), w2_lo_fill(hw, intervals), w2_hi_fill(hw, intervals);
        const PackedOperand w2_lo = sourceWindow(w2_mx, W2_BASE, 256);
        const PackedOperand w2_hi = sourceWindow(w2_mx, W2_BASE + 256 * 128, 256);
        PackedOperand g_first = sourceWindow(g_mx, FFN1_G_SRAM_BASE, 128);
        g_fill.configure("G_r0_SRAM_to_AB0", g_first, false, 0, 0, 128);
        w2_lo_fill.configure("W2_lo_to_WB0", w2_lo, true, 0);
        clearScheduler(scheduler);
        hw.dut->activation_reuse_buffer_bank = 1;
        scheduler.activation_fill = &g_fill; scheduler.weight_fill = &w2_lo_fill;
        scheduler.runUntil([&]() { return g_fill.done && w2_lo_fill.done; });
        // WB0 is now the computation-owned bank while the inactive WB1 loads.
        hw.dut->weight_reuse_buffer_bank = 0;
        w2_hi_fill.configure("W2_hi_to_WB1", w2_hi, true, 1);
        scheduler.activation_fill = nullptr; scheduler.weight_fill = &w2_hi_fill;
        scheduler.runUntil([&]() { return w2_hi_fill.done; });

        for (int block = 0; block < 7; ++block) {
            const int row_offset = ROW_OFFSETS[block], rows = ROW_COUNTS[block];
            if (block != 0) {
                const int groups = (rows + 1) / 2;
                PackedOperand g_rows = sourceWindow(
                    g_mx, FFN1_G_SRAM_BASE + static_cast<uint32_t>(row_offset / 2) * 8 * 256,
                    groups * 16);
                g_fill.configure("G_r" + std::to_string(row_offset) + "_SRAM_to_AB0",
                                 g_rows, false, 0, 0, 128);
                clearScheduler(scheduler);
                hw.dut->activation_reuse_buffer_bank = 1;
                scheduler.activation_fill = &g_fill;
                scheduler.runUntil([&]() { return g_fill.done; }, [&]() {
                    ln2.process(hw);
                    if (hw.dut->n6_done_valid) ln2_done = true;
                    if (hw.dut->n6_error_valid) throwFullN6Error(hw, "G fill/LN2 error");
                });
            }
            // LN consumes one complete 64-column row group at a time.  W2 is
            // split across WB0/WB1, so interleave the two 32-column GEMMs for
            // each two-row group instead of running all low-half rows first.
            for (int group = 0; group < (rows + 1) / 2; ++group) {
                const int group_rows = std::min(2, rows - group * 2);
                for (int column_half = 0; column_half < 2; ++column_half) {
                    GemmJob gemm(hw, intervals);
                    gemm.configure("FFN2_r" + std::to_string(row_offset) + "_g" + std::to_string(group) +
                                       "_c" + std::to_string(column_half),
                                   group_rows, 32, 256, 0, column_half, nullptr, ROW_MAJOR,
                                   nullptr, group * 8, row_offset / 2 + group, column_half * 16);
                    clearScheduler(scheduler);
                    scheduler.gemm = &gemm;
                    scheduler.runUntil([&]() { return gemm.done; }, [&]() {
                        ln2.process(hw);
                        // The last LN2 completion pulse may precede GemmJob::done;
                        // retain it here rather than waiting forever after the loop.
                        if (hw.dut->n6_done_valid) ln2_done = true;
                        if (hw.dut->n6_error_valid) throwFullN6Error(hw, "FFN2/LN2 error");
                    });
                    ffn2_all_done = ffn2_all_done && gemm.done;
                    ffn2_issue_total += gemm.stats.issue;
                    ffn2_stall_total += gemm.softmax_credit_stalls;
                }
            }
        }
        clearScheduler(scheduler);
        scheduler.runUntil([&]() {
            return ln2_done && !hw.dut->n6_busy && ln2.entry_count == 100 &&
                   hw.dut->n6_wb_entry_writes == 200 && hw.dut->n6_wb_y_writes == 800;
        }, [&]() {
            ln2.process(hw);
            if (hw.dut->n6_done_valid) ln2_done = true;
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "LN2/writeback error");
        });
        checkN6Protocol(ln2, "LN2");
        const uint64_t full_done = hw.cycles;
        dumpN6Full("ln2", ln2);

        std::ofstream traffic(fullPath("traffic.csv"));
        traffic << "cycle,sram_read_addr,sram_read_bytes,sram_write_bytes,sram_init_write_bytes,"
                   "ab_read_bank,ab_read_bytes,ab_write_bank,ab_write_bytes,"
                   "wb_read_bank,wb_read_bytes,wb_write_bank,wb_write_bytes\n";
        for (const TrafficSample& sample : hw.traffic) {
            traffic << sample.cycle << ',' << sample.sram_read_addr << ',' << sample.sram_read_bytes << ','
                    << sample.sram_write_bytes << ',' << sample.sram_init_write_bytes << ','
                    << sample.ab_read_bank << ',' << sample.ab_read_bytes << ','
                    << sample.ab_write_bank << ',' << sample.ab_write_bytes << ','
                    << sample.wb_read_bank << ',' << sample.wb_read_bytes << ','
                    << sample.wb_write_bank << ',' << sample.wb_write_bytes << '\n';
        }

        std::ofstream timeline(fullPath("timeline.json"));
        timeline << "{\n  \"core_start\":" << core_start << ",\"core_end\":" << full_done << ",\n"
                 << "  \"stages\":[\n"
                 << "    {\"name\":\"Attention+AWc+residual1+LN1\",\"start\":" << core_start
                 << ",\"end\":" << ln1_done_cycle << "},\n"
                 << "    {\"name\":\"FFN1+bias+GELU+G_quant\",\"start\":" << ln1_done_cycle
                 << ",\"end\":" << ffn1_done_cycle << "},\n"
                 << "    {\"name\":\"FFN2+residual2+LN2\",\"start\":" << ln2_start
                 << ",\"end\":" << full_done << "}\n  ],\n"
                 << "  \"ln_windows\":[\n"
                 << "    {\"name\":\"residual1+LN1\",\"start\":" << ln1_start << ",\"end\":" << ln1_done_cycle << "},\n"
                 << "    {\"name\":\"residual2+LN2\",\"start\":" << ln2_start << ",\"end\":" << full_done << "}\n  ],\n"
                 << "  \"intervals\":[\n";
        for (size_t i = 0; i < intervals.size(); ++i) {
            const Interval& event = intervals[i];
            timeline << "    {\"name\":\"" << event.name << "\",\"kind\":\"" << event.kind
                     << "\",\"start\":" << event.start << ",\"end\":" << event.end << "}"
                     << (i + 1 == intervals.size() ? "\n" : ",\n");
        }
        timeline << "  ]\n}\n";

        const bool pass = softmax_rtl.done() && ffn2_all_done && ln1_done && ln2_done &&
            ln1.entry_count == 100 && ln2.entry_count == 100 &&
            hw.dut->ffn1_dbg_tile_drops == 0 && hw.dut->n6_dbg_tile_drops == 0 &&
            hw.dut->n6_wb_y_writes == 800 && hw.dut->n6_wb_entry_writes == 200 &&
            hw.max_read_bytes_per_cycle <= 32 && hw.max_write_bytes_per_cycle <= 32;
        std::ofstream json(output_path);
        json << std::setprecision(12) << "{\n"
             << "  \"status\":\"" << (pass ? "RTL_COMPLETE_PASS_PENDING_GOLDEN" : "FAIL") << "\",\n"
             << "  \"configuration\":\"2 MXE x 2 lane, 528-bit AB/WB Entries, four-lane VXE\",\n"
             << "  \"rtl_scope\":\"Attention, FFN1 ACC65/Q8.8+bias+GELU+signed-MXFP8, FFN2 ACC65, both residuals, LN1/LN2 and SRAM writeback\",\n"
             << "  \"gelu_model\":\"RTL Q8.8 LUT512/Q20, 4 lanes, II=1; no software GELU in the measured path\",\n"
             << "  \"core_start_cycle\":" << core_start << ",\"ln1_done_cycle\":" << ln1_done_cycle
             << ",\"ffn1_quant_done_cycle\":" << ffn1_done_cycle << ",\"ln2_start_cycle\":" << ln2_start
             << ",\"full_done_cycle\":" << full_done << ",\n"
             << "  \"attention_ln1_cycles\":" << ln1_done_cycle-core_start
             << ",\"ffn1_and_g_quant_cycles\":" << ffn1_done_cycle-ln1_done_cycle
             << ",\"ffn2_ln2_cycles\":" << full_done-ln2_start
             << ",\"single_encoder_cycles\":" << full_done-core_start
             << ",\"single_encoder_microseconds_150mhz\":" << static_cast<double>(full_done-core_start)/150.0
             << ",\"initial_x_wq_start_cycle\":" << initial_x_wq_start
             << ",\"single_encoder_with_initial_x_wq_cycles\":" << full_done-initial_x_wq_start
             << ",\"single_encoder_with_initial_x_wq_microseconds_150mhz\":" << static_cast<double>(full_done-initial_x_wq_start)/150.0 << ",\n"
             << "  \"ffn1_task_cycles\":[";
        for (size_t i = 0; i < ffn1_task_cycles.size(); ++i)
            json << ffn1_task_cycles[i] << (i + 1 == ffn1_task_cycles.size() ? "" : ",");
        json << "],\n"
             << "  \"ffn2_issue\":" << ffn2_issue_total << ",\"ffn2_credit_stalls\":" << ffn2_stall_total << ",\n"
             << "  \"softmax_entries\":" << softmax_rtl.entries << ",\"g_entries\":400,\n"
             << "  \"ln1_entries\":" << ln1.entry_count << ",\"ln2_entries\":" << ln2.entry_count
             << ",\"ln1_y_sram_writes\":400,\"ln2_entry_sram_writes\":100"
             << ",\"total_y_sram_writes\":" << hw.dut->n6_wb_y_writes << ",\n"
             << "  \"core_read_bytes\":" << hw.read_bytes-core_read_start
             << ",\"core_write_bytes\":" << hw.write_bytes-core_write_start
             << ",\"max_shared_sram_read_bytes_per_cycle\":" << hw.max_read_bytes_per_cycle
             << ",\"max_shared_sram_write_bytes_per_cycle\":" << hw.max_write_bytes_per_cycle << "\n}\n";
        std::cout << "FULL_ENCODER RTL cycles: Attention+LN1=" << ln1_done_cycle-core_start
                  << " FFN1+G=" << ffn1_done_cycle-ln1_done_cycle
                  << " FFN2+LN2=" << full_done-ln2_start
                  << " total=" << full_done-core_start << " ("
                  << static_cast<double>(full_done-core_start)/150.0 << " us @150MHz)\n";
        std::cout << "FULL_ENCODER_RTL_" << (pass ? "PASS_PENDING_GOLDEN" : "FAIL") << "\n";
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "FULL_ENCODER_ERROR: " << error.what() << "\n";
        return 1;
    }
}
