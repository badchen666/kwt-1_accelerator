// Complete real-RTL KWT-1 layer-0 Encoder regression.
// MXE, Q8.8 conversion, bias, LUT GELU, MXFP8 quantization, residuals, LN and
// Shared-SRAM traffic all execute in RTL.  Host software supplies independent
// Golden checks and testbench control; its wall time is never counted.
#include "encoder_n6_main.cpp"
#ifdef E203_PRELOAD_EXPORT
#include "e203_descriptor_export.hpp"
#endif

#ifdef FFN1_BACKPRESSURE_TRACE
#include "Vdma_parallel_top___024root.h"
#endif

namespace {
// W1 and W2 are both resident before the engine starts.  They share one 64 KiB
// address window without sharing bytes: per 128 B slot, W1 uses codes@+0 and
// scale@+64, while W2 uses codes@+32 and scale@+96.  The existing 128 B DMA
// stride and base+64 scale rule therefore remain unchanged.
const uint32_t W1_BASE = 0x6C000;
const uint32_t W2_BASE = 0x6C020;
// Original X occupies 0x61000..0x64200 and must remain live throughout LN1.
// Keep X1 after it; b1 and final Entries live above the interleaved W1/W2 window.
const uint32_t B1_FP32 = 0x7C000;
const uint32_t N6_PARAM2_BASE = 0x60400;
const uint32_t X1_Y_BASE = 0x64200;
const uint32_t LN2_Y_BASE = 0x67400;
const uint32_t LN2_ENTRY_BASE = 0x7C400;
// Low chunks retain two 2 KiB slots.  FFN1_hi uses nine linear slots
// (18 KiB), while its 72 quantized Entries occupy 36 KiB in DMA layout.
const uint32_t FFN1_Q88_SPILL_BASE = 0x4D000;
const uint32_t FFN1_G_SRAM_BASE = 0x55000;
const uint32_t FFN1_CHUNK0_BASE = 0x4D000;
const uint32_t FFN1_CHUNK1_BASE = 0x55000;
const char* FULL_OUT_DIR = "results/encoder_full";

#ifdef FFN1_BACKPRESSURE_TRACE
// Observation only: sample settled post-edge state during the eleven real FFN1
// tasks.  No signal is driven and no scheduler/RTL behavior is changed.
struct Ffn1BackpressureStats {
    std::string name;
    uint64_t start_cycle = 0, end_cycle = 0, cycles = 0;
    uint64_t max_response = 0, max_credit = 0, max_groups_in_flight = 0;
    uint64_t response_full = 0, credit_full = 0, credit_blocked_read = 0;
    uint64_t response_downstream_stall = 0, spill_read_dma_stall = 0;
    uint64_t bias_read_dma_stall = 0, spill_write_dma_stall = 0;
    uint64_t issue_stall = 0, issue_bias_stall = 0, issue_group_credit_stall = 0;
    uint64_t issue_accept = 0, quant_stall = 0, fill_stall = 0;
    uint64_t response_pushes = 0, response_pops = 0;
    std::array<uint64_t, 9> response_histogram{};
    std::array<uint64_t, 9> credit_histogram{};
};

class Ffn1BackpressureMonitor {
public:
    explicit Ffn1BackpressureMonitor(Hardware& hw) : hw_(hw) {}
    void begin(const std::string& name) {
        current_ = Ffn1BackpressureStats{};
        current_.name = name;
        current_.start_cycle = hw_.cycles;
    }
    void sample() {
        const auto* root = hw_.dut->rootp;
        const unsigned response = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_count;
        const unsigned outstanding = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__spill_outstanding;
        const unsigned credit = response + outstanding;
        const unsigned groups = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__issue_group_count -
                                root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__release_group_count;
        const bool active = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__active;
        const bool bias_loaded = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__bias_loaded;
        const bool has_data = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__current_group_has_data;
        const bool can_read = root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__read_req_count < 64;
        auto& s = current_;
        ++s.cycles;
        s.max_response = std::max<uint64_t>(s.max_response, response);
        s.max_credit = std::max<uint64_t>(s.max_credit, credit);
        s.max_groups_in_flight = std::max<uint64_t>(s.max_groups_in_flight, groups);
        ++s.response_histogram[std::min(response, 8u)];
        ++s.credit_histogram[std::min(credit, 8u)];
        s.response_full += response == 8;
        s.credit_full += credit == 8;
        s.credit_blocked_read += active && bias_loaded && has_data && can_read && credit >= 8;
        // hidden_valid == (response_count != 0), hidden_ready == chain_acc_ready.
        // These are two names for the same interface, so count them only once.
        s.response_downstream_stall += response != 0 &&
            !root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__chain_acc_ready;
        s.spill_read_dma_stall += root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__spill_request &&
            !root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__spill_req_fire;
        s.bias_read_dma_stall += root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__bias_request &&
            !root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__bias_req_fire;
        s.spill_write_dma_stall += hw_.dut->dbg_mem_wr_valid && hw_.dut->ffn1_busy &&
            !hw_.dut->dbg_mem_wr_ready;
        const bool issue_valid = hw_.dut->mxe_valid_in;
        const bool issue_ready = hw_.dut->ffn1_issue_ready;
        s.issue_stall += issue_valid && !issue_ready;
        s.issue_bias_stall += issue_valid && active && !bias_loaded;
        s.issue_group_credit_stall += issue_valid && !issue_ready && active && bias_loaded && groups >= 2;
        s.issue_accept += issue_valid && issue_ready;
        s.quant_stall += hw_.dut->ffn1_dbg_gelu_valid && !hw_.dut->ffn1_dbg_gelu_accept;
        s.fill_stall += root->dma_parallel_top__DOT__ffn1_fill_valid && !hw_.dut->ffn1_dbg_fill_valid;
        s.response_pushes += root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_push;
        s.response_pops += root->dma_parallel_top__DOT__u_ffn1_gelu__DOT__response_pop;
    }
    void finish() {
        current_.end_cycle = hw_.cycles;
        records_.push_back(current_);
    }
    void write(const std::string& path) const {
        Ffn1BackpressureStats total;
        total.name = "ALL_FFN1_TASKS";
        for (const auto& s : records_) {
            total.cycles += s.cycles;
            total.max_response = std::max(total.max_response, s.max_response);
            total.max_credit = std::max(total.max_credit, s.max_credit);
            total.max_groups_in_flight = std::max(total.max_groups_in_flight, s.max_groups_in_flight);
#define ADD_BACKPRESSURE_FIELD(field) total.field += s.field
            ADD_BACKPRESSURE_FIELD(response_full); ADD_BACKPRESSURE_FIELD(credit_full);
            ADD_BACKPRESSURE_FIELD(credit_blocked_read); ADD_BACKPRESSURE_FIELD(response_downstream_stall);
            ADD_BACKPRESSURE_FIELD(spill_read_dma_stall); ADD_BACKPRESSURE_FIELD(bias_read_dma_stall);
            ADD_BACKPRESSURE_FIELD(spill_write_dma_stall); ADD_BACKPRESSURE_FIELD(issue_stall);
            ADD_BACKPRESSURE_FIELD(issue_bias_stall); ADD_BACKPRESSURE_FIELD(issue_group_credit_stall);
            ADD_BACKPRESSURE_FIELD(issue_accept); ADD_BACKPRESSURE_FIELD(quant_stall);
            ADD_BACKPRESSURE_FIELD(fill_stall); ADD_BACKPRESSURE_FIELD(response_pushes);
            ADD_BACKPRESSURE_FIELD(response_pops);
#undef ADD_BACKPRESSURE_FIELD
            for (int i = 0; i <= 8; ++i) {
                total.response_histogram[i] += s.response_histogram[i];
                total.credit_histogram[i] += s.credit_histogram[i];
            }
        }
        std::ofstream json(path);
        json << "{\n  \"scope\":\"real sample00_down KWT-1 layer0, two low tasks plus continuous FFN1_hi; post-edge observation only\",\n"
             << "  \"response_depth\":8,\n  \"tasks\":[\n";
        auto emit = [&json](const Ffn1BackpressureStats& s) {
            json << "    {\"name\":\"" << s.name << "\",\"start_cycle\":" << s.start_cycle
                 << ",\"end_cycle\":" << s.end_cycle << ",\"cycles\":" << s.cycles
                 << ",\"max_response\":" << s.max_response << ",\"max_credit\":" << s.max_credit
                 << ",\"max_groups_in_flight\":" << s.max_groups_in_flight
                 << ",\"response_full\":" << s.response_full << ",\"credit_full\":" << s.credit_full
                 << ",\"credit_blocked_read\":" << s.credit_blocked_read
                 << ",\"response_downstream_stall\":" << s.response_downstream_stall
                 << ",\"spill_read_dma_stall\":" << s.spill_read_dma_stall
                 << ",\"bias_read_dma_stall\":" << s.bias_read_dma_stall
                 << ",\"spill_write_dma_stall\":" << s.spill_write_dma_stall
                 << ",\"issue_stall\":" << s.issue_stall << ",\"issue_bias_stall\":" << s.issue_bias_stall
                 << ",\"issue_group_credit_stall\":" << s.issue_group_credit_stall
                 << ",\"issue_accept\":" << s.issue_accept << ",\"quant_stall\":" << s.quant_stall
                 << ",\"fill_stall\":" << s.fill_stall << ",\"response_pushes\":" << s.response_pushes
                 << ",\"response_pops\":" << s.response_pops << ",\"response_histogram\":[";
            for (int i = 0; i <= 8; ++i) json << s.response_histogram[i] << (i == 8 ? "" : ",");
            json << "],\"credit_histogram\":[";
            for (int i = 0; i <= 8; ++i) json << s.credit_histogram[i] << (i == 8 ? "" : ",");
            json << "]}";
        };
        for (size_t i = 0; i < records_.size(); ++i) {
            emit(records_[i]); json << (i + 1 == records_.size() ? "\n" : ",\n");
        }
        json << "  ],\n  \"total\":"; emit(total); json << "\n}\n";
        if (!json) throw std::runtime_error("failed to write FFN1 backpressure JSON");
    }
private:
    Hardware& hw_;
    Ffn1BackpressureStats current_;
    std::vector<Ffn1BackpressureStats> records_;
};
#endif

void writeFp32Vector(Hardware& hw, uint32_t base, const Matrix& values) {
    if (values.data.size() % 8) throw std::runtime_error("FP32 vector is not a multiple of eight");
    for (size_t line = 0; line < values.data.size() / 8; ++line) {
        std::array<uint32_t, 8> words{};
        for (int lane = 0; lane < 8; ++lane) words[lane] = floatBits(values.data[line * 8 + lane]);
        hw.initWrite(base + line * 32, words);
    }
}

#ifdef ENCODER_GELU_RTL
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
#endif

std::string fullPath(const std::string& name) { return std::string(FULL_OUT_DIR) + "/" + name; }

void dumpMatrix(const std::string& name, const Matrix& matrix) {
    const std::vector<uint8_t> bytes = matrixBytes(matrix);
    std::ofstream out(fullPath(name), std::ios::binary);
    out.write(reinterpret_cast<const char*>(bytes.data()), bytes.size());
    if (!out) throw std::runtime_error("failed matrix dump: " + name);
}

void dumpPacked(const std::string& name, const PackedOperand& operand) {
    std::ofstream codes(fullPath(name + "_codes.bin"), std::ios::binary);
    std::ofstream scales(fullPath(name + "_scales.bin"), std::ios::binary);
    for (const Block& block : operand.blocks) {
        codes.write(reinterpret_cast<const char*>(block.codes.data()), block.codes.size());
        scales.write(reinterpret_cast<const char*>(&block.scale), sizeof(block.scale));
    }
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
    for (int entry = 0; entry < 50; ++entry) {
        for (int word = 31; word >= 0; --word)
            data << std::hex << std::setw(8) << std::setfill('0') << capture.entry_data[entry][word];
        data << "\n";
        scale << std::hex << std::setw(8) << std::setfill('0') << capture.entry_scale[entry] << "\n";
    }
}

PackedOperand entriesToOperand(const N6Capture& capture) {
    PackedOperand result;
    result.lines = 99; result.k = 64; result.kblocks = 2; result.fill_block_count = 50;
    result.blocks.resize(99 * 2);
    for (int entry = 0; entry < 50; ++entry) {
        const int rg = entry / 2, kb = entry % 2;
        for (int lane = 0; lane < 4; ++lane) {
            const int row = rg * 4 + lane;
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
    if (!seen_ok || capture.acc_count != 400 || capture.residual_count != 800 ||
        capture.y_count != 800 || capture.entry_count != 50)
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

class SoftwareGelu {
public:
    Matrix bias_output, output;
    explicit SoftwareGelu(Hardware& hw) : hw_(hw) {}
    void configure(GenericWriteJob* writer, int rows) {
        writer_ = writer; rows_ = rows;
        bias_output = output = Matrix(rows, 256);
        seen_.assign(static_cast<size_t>(rows) * 32, false);
        group_count_.assign((rows + 3) / 4, 0);
        queue_.clear(); seen_count_ = available_ = 0;
        writer_->available = 0;
    }
    void process() {
        if (hw_.dut->ffn1_dbg_valid) {
            if (hw_.dut->ffn1_dbg_error) {
                std::ostringstream message;
                message << "FFN1 bias FP32 conversion error at cycle " << hw_.cycles
                        << " tag=" << hw_.dut->ffn1_dbg_tag
                        << " error=0x" << std::hex << hw_.dut->ffn1_dbg_error;
                throw std::runtime_error(message.str());
            }
            const uint32_t tag = hw_.dut->ffn1_dbg_tag;
            if (tag >= seen_.size() || seen_[tag]) throw std::runtime_error("FFN1 bias tag duplicate/out of range");
            seen_[tag] = true;
            ++seen_count_;
            Event event; event.ready_cycle = hw_.cycles + 4; event.tag = tag;
            const int row = tag / 32, pair = tag % 32;
            for (int lane = 0; lane < 8; ++lane) {
                const uint32_t bits = hw_.dut->ffn1_dbg_fp32[lane];
                event.bits[lane] = bits;
                bias_output.at(row, pair * 8 + lane) = bitsFloat(bits);
            }
            queue_.push_back(event);
        }
        while (!queue_.empty() && queue_.front().ready_cycle <= hw_.cycles) {
            const Event event = queue_.front(); queue_.pop_front();
            const int row = event.tag / 32, pair = event.tag % 32;
            for (int lane = 0; lane < 8; ++lane) {
                const double x = static_cast<double>(bitsFloat(event.bits[lane]));
                const float value = static_cast<float>(0.5 * x * (1.0 + std::erf(x / std::sqrt(2.0))));
                output.at(row, pair * 8 + lane) = value;
                appendUint32(writer_->bytes, event.tag * 32 + lane * 4, floatBits(value));
            }
            const int rg = row / 4;
            if (++group_count_[rg] == std::min(4, rows_ - rg * 4) * 32)
                available_ = static_cast<size_t>(std::min(rows_, (rg + 1) * 4)) * 1024;
        }
        // GemmJob tracks raw MXE groups.  Clamp its credit to the later of the
        // real bias output and this four-cycle software-GELU timing model.
        writer_->available = available_;
    }
    bool idle() const { return seen_count_ == seen_.size() && queue_.empty(); }
private:
    struct Event { uint64_t ready_cycle = 0; uint32_t tag = 0; std::array<uint32_t, 8> bits{}; };
    Hardware& hw_;
    GenericWriteJob* writer_ = nullptr;
    int rows_ = 0, seen_count_ = 0;
    size_t available_ = 0;
    std::vector<bool> seen_;
    std::vector<int> group_count_;
    std::deque<Event> queue_;
};

#ifdef ENCODER_GELU_RTL
class RtlGeluCapture {
public:
    uint64_t start = 0, end = 0;
    explicit RtlGeluCapture(Hardware& hw) : hw_(hw) {}
    void configure(PackedOperand& destination, int row_offset, int dst_bank,
                   int dst_entry, int expected_entries, bool sram_mode = false) {
        destination_ = &destination;
        row_offset_ = row_offset;
        dst_bank_ = dst_bank;
        dst_entry_ = dst_entry;
        expected_entries_ = expected_entries;
        sram_mode_ = sram_mode;
        entry_count_ = gelu_count_ = raw_tile_count_ = 0;
        sram_beat_ = 0;
        pending_block_ = Block{};
        raw_.assign(static_cast<size_t>(expected_entries) * 8 * 16, 0);
        raw_sign_.assign(raw_.size(), 0);
        activated_.assign(static_cast<size_t>(expected_entries) * 16 * 8, 0);
        start = end = hw_.cycles;
    }
    void process() {
        if (hw_.dut->dbg_mxe_acc65_valid) {
            if (raw_tile_count_ >= expected_entries_ * 8)
                throw std::runtime_error("RTL GELU received too many ACC65 tiles");
            for (int lane = 0; lane < 16; ++lane) {
                const size_t index = static_cast<size_t>(raw_tile_count_) * 16 + lane;
                const int bit = lane * 65;
                const uint64_t low = wideWord(hw_.dut->dbg_mxe_acc65_sum.data(), bit);
                const uint64_t high = wideWord(hw_.dut->dbg_mxe_acc65_sum.data(), bit + 32);
                raw_[index] = low | (high << 32);
                raw_sign_[index] = (hw_.dut->dbg_mxe_acc65_sum[bit / 32 + 2] >> (bit % 32)) & 1u;
            }
            ++raw_tile_count_;
        }
        if (hw_.dut->ffn1_dbg_gelu_accept) {
            const int expected_group = gelu_count_ / 128;
            const int expected_pair = gelu_count_ % 128;
            if (hw_.dut->ffn1_dbg_gelu_row_group != expected_group ||
                hw_.dut->ffn1_dbg_gelu_pair_index != expected_pair)
                throw std::runtime_error("RTL GELU vector metadata/order mismatch");
            for (int lane = 0; lane < 8; ++lane)
                activated_[static_cast<size_t>(gelu_count_) * 8 + lane] =
                    (hw_.dut->ffn1_dbg_gelu_data[lane / 2] >> ((lane % 2) * 16)) & 0xFFFFu;
            ++gelu_count_;
        }
        if (sram_mode_) processSramFill();
        else processFill();
    }
    // Also used on the exact cycle where the AB0 write gate is released.
    void processFill() {
        if (!hw_.dut->ffn1_dbg_fill_valid) return;
        const int physical = hw_.dut->ffn1_dbg_fill_entry;
        const int local = physical - dst_entry_;
        if (hw_.dut->ffn1_dbg_fill_bank != dst_bank_ || local != entry_count_ ||
            local < 0 || local >= expected_entries_) {
            std::ostringstream message;
            message << "RTL GELU Entry address/bank/order mismatch at cycle " << hw_.cycles
                    << " row_offset=" << row_offset_ << " physical=" << physical
                    << " local=" << local << " expected=" << entry_count_
                    << " bank=" << static_cast<unsigned>(hw_.dut->ffn1_dbg_fill_bank)
                    << "/" << dst_bank_ << " enable=" << static_cast<unsigned>(hw_.dut->ffn1_fill_enable);
            throw std::runtime_error(message.str());
        }
        const int kb = local % 8;
        if (hw_.dut->ffn1_dbg_fill_last != (kb == 7))
            throw std::runtime_error("RTL GELU Entry last flag mismatch");
        for (int lane = 0; lane < 4; ++lane) {
            const int row = row_offset_ + (local / 8) * 4 + lane;
            if (row >= 99) continue;
            Block block;
            block.scale = (hw_.dut->ffn1_dbg_fill_scale >> (lane * 8)) & 0xFFu;
            for (int element = 0; element < 32; ++element) {
                const int index = lane * 32 + element;
                block.codes[element] =
                    (hw_.dut->ffn1_dbg_fill_data[index / 4] >> ((index % 4) * 8)) & 0xFFu;
            }
            destination_->blocks[row * 8 + kb] = block;
        }
        ++entry_count_;
        end = hw_.cycles;
    }
    void processSramFill() {
        if (!hw_.mem_wr_accepted || hw_.mem_wr_addr < FFN1_G_SRAM_BASE ||
            hw_.mem_wr_addr >= FFN1_G_SRAM_BASE + static_cast<uint32_t>(expected_entries_) * 512)
            return;
        const int lane = sram_beat_ / 2;
        const bool scale_phase = (sram_beat_ & 1) != 0;
        const uint32_t expected_addr = FFN1_G_SRAM_BASE +
            static_cast<uint32_t>(entry_count_) * 512 + static_cast<uint32_t>(lane) * 128 +
            (scale_phase ? 64 : 0);
        const uint32_t expected_strb = scale_phase ? 1u : 0xFFFFFFFFu;
        if (hw_.mem_wr_addr != expected_addr || hw_.mem_wr_strb != expected_strb)
            throw std::runtime_error("RTL GELU SRAM Entry address/strobe/order mismatch");
        if (!scale_phase) {
            for (int element = 0; element < 32; ++element)
                pending_block_.codes[element] =
                    (hw_.mem_wr_data[element / 4] >> ((element % 4) * 8)) & 0xFFu;
        } else {
            pending_block_.scale = hw_.mem_wr_data[0] & 0xFFu;
            const int local = entry_count_;
            const int row = row_offset_ + (local / 8) * 4 + lane;
            const int kb = local % 8;
            if (row < 99) destination_->blocks[row * 8 + kb] = pending_block_;
        }
        ++sram_beat_;
        if (sram_beat_ == 8) {
            sram_beat_ = 0;
            ++entry_count_;
            end = hw_.cycles;
        }
    }
    bool done() const {
        return entry_count_ == expected_entries_ && gelu_count_ == expected_entries_ * 16 &&
               raw_tile_count_ == expected_entries_ * 8;
    }
    int entries() const { return entry_count_; }
    void dumpRaw(const std::string& name, int first_entry = 0, int entries = -1) const {
        if (entries < 0) entries = expected_entries_ - first_entry;
        if (first_entry < 0 || entries < 0 || first_entry + entries > expected_entries_)
            throw std::runtime_error("invalid RTL GELU raw dump range");
        const size_t begin = static_cast<size_t>(first_entry) * 128;
        const size_t end = begin + static_cast<size_t>(entries) * 128;
        std::ofstream out(fullPath(name + ".hex"));
        for (size_t index = begin; index < end; ++index)
            out << static_cast<unsigned>(raw_sign_[index]) << std::hex
                << std::setw(16) << std::setfill('0') << raw_[index] << "\n";
        std::ofstream activated(fullPath(name + "_activated.hex"));
        for (size_t index = begin; index < end; ++index)
            activated << std::hex << std::setw(4) << std::setfill('0') << activated_[index] << "\n";
    }
private:
    Hardware& hw_;
    PackedOperand* destination_ = nullptr;
    int row_offset_ = 0, dst_bank_ = 0, dst_entry_ = 0;
    int expected_entries_ = 0, entry_count_ = 0, gelu_count_ = 0, raw_tile_count_ = 0;
    bool sram_mode_ = false;
    int sram_beat_ = 0;
    Block pending_block_{};
    std::vector<uint64_t> raw_;
    std::vector<uint8_t> raw_sign_;
    std::vector<uint16_t> activated_;
};

#endif

void mergeBlocks(PackedOperand& destination, const PackedOperand& source, int row_offset) {
    for (int row = 0; row < source.lines; ++row) for (int kb = 0; kb < 8; ++kb)
        destination.blocks[(row + row_offset) * 8 + kb] = source.at(row, kb);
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
#ifdef ENCODER_GELU_RTL
        hw.dut->ffn1_spill_base = FFN1_Q88_SPILL_BASE;
        hw.dut->ffn1_g_sram_mode = 0;
        hw.dut->ffn1_g_sram_base = FFN1_G_SRAM_BASE;
        hw.dut->ffn1_row_group_base = 0;
        hw.dut->ffn1_dst_bank = 0;
        hw.dut->ffn1_dst_entry = 0;
        hw.dut->ffn1_entry_count = 0;
        hw.dut->ffn1_fill_enable = 1;
#endif
        std::vector<Interval> intervals;
        const PackedOperand x_mx = makeOfflineOperand(x, false, X_BASE);
        const PackedOperand wq_mx = makeOfflineOperand(wq, true, WQ_BASE);
        const PackedOperand wk_mx = makeOfflineOperand(wk, true, WK_BASE);
        const PackedOperand wv_mx = makeOfflineOperand(wv, true, WV_BASE);
        const PackedOperand wc_mx = makeOfflineOperand(wc, true, WC_BASE);
        const PackedOperand w1_mx = makeOfflineOperand(tensors.at("W1"), true, W1_BASE);
        const PackedOperand w2_mx = makeOfflineOperand(tensors.at("W2"), true, W2_BASE);
        std::array<uint32_t, 8> zero{};
        hw.initWrite(ZERO_FP32, zero); hw.initWrite(ZERO_FP32 + 64, zero, 1u);
        preloadOperand(hw, x_mx); preloadOperand(hw, wq_mx); preloadOperand(hw, wk_mx);
        preloadOperand(hw, wv_mx); preloadOperand(hw, wc_mx);
        preloadOperand(hw, w1_mx); preloadOperand(hw, w2_mx);
        initializeN6Inputs(hw, x, tensors.at("g1_q88"), tensors.at("be1_q88"), bc);
        writeQ88Words(hw, N6_PARAM2_BASE, tensors.at("g2_q88"));
        writeQ88Words(hw, N6_PARAM2_BASE + 128, tensors.at("be2_q88"));
        writeQ88Words(hw, N6_PARAM2_BASE + 256, tensors.at("b2_q88"));
#ifdef ENCODER_GELU_RTL
        writeQ88Vector256(hw, B1_FP32, tensors.at("b1"));
#else
        writeFp32Vector(hw, B1_FP32, tensors.at("b1"));
#endif

#ifdef E203_PRELOAD_EXPORT
        e203_export::exportImage(hw, FULL_OUT_DIR);
        std::cout << "E203_PRELOAD_EXPORT_PASS writes=" << hw.e203_init_records.size() << "\n";
        return 0;
#endif

        Scheduler scheduler(hw);
        FillJob x_fill(hw, intervals), wq_fill(hw, intervals), wk_fill(hw, intervals), wv_fill(hw, intervals), wc_fill(hw, intervals);
        x_fill.configure("initial_X_to_AB0", x_mx, false, 0);
        wq_fill.configure("initial_Wq_to_WB0", wq_mx, true, 0);
        scheduler.activation_fill = &x_fill; scheduler.weight_fill = &wq_fill;
        const uint64_t initial_x_wq_start = hw.cycles;
        scheduler.runUntil([&]() { return x_fill.done && wq_fill.done; });
        const uint64_t core_start = hw.cycles;
        const uint64_t core_read_start = hw.read_bytes, core_write_start = hw.write_bytes;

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
        dumpPacked("q_mxfp8", q_quant.result);
        dumpPacked("k_mxfp8", k_quant.result);
        dumpPacked("v_mxfp8", v_quant.result);
        softmax_rtl.dumpEntries(fullPath("p_entries.bin"));
        {
            std::ofstream out(fullPath("v_fp32.bin"), std::ios::binary);
            out.write(reinterpret_cast<const char*>(v_writer.bytes.data()), v_writer.bytes.size());
        }
        {
            std::ofstream out(fullPath("pv_buffer.bin"), std::ios::binary);
            const auto* r = hw.dut->rootp;
            const auto& p_mem = r->dma_parallel_top__DOT__u_mxe__DOT__u_activation_reuse_buffer__DOT__g_lane_group__BRA__0__KET____DOT__u_bank0__DOT__mem;
            const auto& v_mem = r->dma_parallel_top__DOT__u_mxe__DOT__u_weight_cache__DOT__g_lane_group__BRA__0__KET____DOT__u_bank0__DOT__mem;
            auto dumpEntries = [&](const auto& mem, unsigned count) {
                for (unsigned entry = 0; entry < count; ++entry) {
                    for (unsigned lane = 0; lane < 4; ++lane) {
                        for (unsigned byte = 0; byte < 33; ++byte) {
                            const uint8_t value = (mem[entry][lane * 8 + byte / 4] >> ((byte % 4) * 8)) & 0xFFu;
                            out.write(reinterpret_cast<const char*>(&value), 1);
                        }
                    }
                }
            };
            dumpEntries(p_mem, 100);
            dumpEntries(v_mem, 64);
        }
        o_lo_writer.configure("O_lo_streaming_writeback", O_LO_FP32, 64 * 64 * 4);
        pv_lo_gemm.configure("PV_lo", 64, 64, 99, 0, 0, &o_lo_writer, ROW_MAJOR);
        a_lo_quant.configure("A_lo", pv_lo_gemm.output, false, O_LO_FP32, &o_lo_writer, false, 1, 0, 0);
        scheduler.gemm = &pv_lo_gemm; scheduler.writer = &o_lo_writer; scheduler.quant = &a_lo_quant;
        scheduler.runUntil([&]() { return pv_lo_gemm.done && o_lo_writer.done && a_lo_quant.done && softmax_rtl.pHiReady(); });
        a_lo_quant.refreshExpected(pv_lo_gemm.output); a_lo_quant.validateExpected();
        o_hi_writer.configure("O_hi_streaming_writeback", O_HI_FP32, 35 * 64 * 4);
        pv_hi_gemm.configure("PV_hi", 35, 64, 99, 0, 0, &o_hi_writer, ROW_MAJOR, nullptr, 64);
        a_hi_quant.configure("A_hi", pv_hi_gemm.output, false, O_HI_FP32, &o_hi_writer, false, 1, 0, 32);
        scheduler.gemm = &pv_hi_gemm; scheduler.writer = &o_hi_writer;
        scheduler.softmax = nullptr; scheduler.quant = &a_hi_quant; scheduler.weight_fill = nullptr;
        scheduler.runUntil([&]() { return pv_hi_gemm.done && o_hi_writer.done; });
        wc_fill.configure("Wc_to_WB0", wc_mx, true, 0);
        hw.dut->weight_reuse_buffer_bank = 1;
        scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.quant = &a_hi_quant; scheduler.weight_fill = &wc_fill;
        scheduler.runUntil([&]() { return a_hi_quant.done && wc_fill.done; });
        a_hi_quant.refreshExpected(pv_hi_gemm.output); a_hi_quant.validateExpected();
        PackedOperand a_mx;
        a_mx.lines = 99; a_mx.k = 64; a_mx.kblocks = 2; a_mx.blocks.resize(99 * 2);
        for (int row = 0; row < 99; ++row) for (int kb = 0; kb < 2; ++kb)
            a_mx.blocks[row * 2 + kb] = row < 64 ? a_lo_quant.result.at(row, kb) : a_hi_quant.result.at(row - 64, kb);
        dumpPacked("a_mxfp8", a_mx);
        dumpPacked("wc_mxfp8", wc_mx);
        {
            std::ofstream lo(fullPath("pv_lo_fp32.bin"), std::ios::binary);
            std::ofstream hi(fullPath("pv_hi_fp32.bin"), std::ios::binary);
            lo.write(reinterpret_cast<const char*>(o_lo_writer.bytes.data()), o_lo_writer.bytes.size());
            hi.write(reinterpret_cast<const char*>(o_hi_writer.bytes.data()), o_hi_writer.bytes.size());
        }

        // LN1: real Wc ACC65 -> Q8.8 -> bc + X -> LN, plus real Y SRAM writeback.
        hw.dut->n6_param_base = N6_PARAM_BASE; hw.dut->n6_x_base = N6_X_BASE;
        hw.dut->n6_y_dst_base = X1_Y_BASE; hw.dut->n6_entry_dst_base = 0;
        hw.dut->n6_entry_to_sram = 0; hw.dut->n6_dst_bank = 0;
        hw.dut->n6_start_valid = 1;
        const uint64_t ln1_start = hw.cycles;
        scheduler.quant = nullptr; scheduler.weight_fill = nullptr; scheduler.gemm = nullptr; scheduler.writer = nullptr;
        scheduler.step(); hw.dut->n6_start_valid = 0;
        scheduler.runUntil([&]() { return hw.dut->n6_params_ready; });
        N6Capture ln1;
        bool ln1_done = false;
        wc_gemm.configure("Wc", 99, 64, 64, 1, 0, nullptr, ROW_MAJOR);
        scheduler.gemm = &wc_gemm;
        scheduler.runUntil([&]() { return ln1_done && !hw.dut->n6_busy && ln1.entry_count == 50 &&
            hw.dut->n6_wb_y_writes == 400; }, [&]() {
            ln1.process(hw);
            if (hw.dut->n6_done_valid) ln1_done = true;
            if (hw.dut->n6_error_valid) throw std::runtime_error("LN1 N6/writeback error");
        });
        checkN6Protocol(ln1, "LN1");
        const uint64_t ln1_done_cycle = hw.cycles;
        dumpN6Full("ln1", ln1);
        const PackedOperand x1_mx = entriesToOperand(ln1);
        dumpPacked("x1_mxfp8", x1_mx);

        // Wc/WB0 is dead after LN1.  W1 takes WB0; W2 preloads into WB1 during
        // the first FFN1 chunk, so no third weight bank is needed.
        FillJob w1_fill(hw, intervals), w2_fill(hw, intervals);
        w1_fill.configure("W1_to_WB0", w1_mx, true, 0);
        // Wc has retired, so move the read ownership to WB1 before replacing
        // WB0.  The adapter intentionally rejects writes into the active bank.
        hw.dut->weight_reuse_buffer_bank = 1;
        scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.quant = nullptr;
        scheduler.weight_fill = &w1_fill; scheduler.activation_fill = nullptr;
        scheduler.runUntil([&]() { return w1_fill.done; });
        // W2 is already resident in its interleaved source slots; only the
        // shared-SRAM-to-WB1 transfer remains in the compute timeline.
        dumpPacked("w1_mxfp8", w1_mx);
        w2_fill.configure("W2_to_WB1", w2_mx, true, 1);

        PackedOperand g_mx;
        g_mx.lines = 99; g_mx.k = 256; g_mx.kblocks = 8; g_mx.fill_block_count = 200;
        g_mx.blocks.resize(99 * 8);
#ifdef ENCODER_GELU_RTL
        std::vector<uint64_t> ffn1_lo_cycles(2);
        uint64_t ffn1_hi_stream_cycles = 0, ffn1_hi_ab0_fill_cycles = 0;
        RtlGeluCapture gelu_capture(hw);
#ifdef FFN1_BACKPRESSURE_TRACE
        Ffn1BackpressureMonitor backpressure(hw);
#endif
        for (int chunk = 0; chunk < 2; ++chunk) {
            GemmJob gemm(hw, intervals);
            const uint64_t task_start = hw.cycles;
            gemm.configure("FFN1_c" + std::to_string(chunk), 32, 256, 64, 0, 0,
                           nullptr, ROW_MAJOR, nullptr, chunk * 16, chunk * 8);
            gelu_capture.configure(g_mx, chunk * 32, 1, chunk * 64, 64);
            scheduler.gemm = &gemm; scheduler.writer = nullptr; scheduler.quant = nullptr;
            scheduler.weight_fill = chunk == 0 ? &w2_fill : nullptr;
            scheduler.activation_fill = nullptr; scheduler.softmax = nullptr;
            hw.dut->ffn1_bias_base = B1_FP32;
            hw.dut->ffn1_g_sram_mode = 0;
            hw.dut->ffn1_row_group_base = chunk * 8;
            hw.dut->ffn1_dst_bank = 1;
            hw.dut->ffn1_dst_entry = chunk * 64;
            hw.dut->ffn1_entry_count = 64;
            hw.dut->ffn1_fill_enable = 1;
            hw.dut->ffn1_start_valid = 1;
            scheduler.step(); hw.dut->ffn1_start_valid = 0;
#ifdef FFN1_BACKPRESSURE_TRACE
            backpressure.begin("FFN1_rgbase" + std::to_string(hw.dut->ffn1_row_group_base));
#endif
            bool chain_done = false;
            scheduler.runUntil([&]() { return gemm.done && gelu_capture.done() && chain_done &&
                (chunk != 0 || w2_fill.done); }, [&]() {
                gelu_capture.process();
#ifdef FFN1_BACKPRESSURE_TRACE
                backpressure.sample();
#endif
                if (hw.dut->ffn1_done_valid) chain_done = true;
                if (hw.dut->ffn1_error_valid) {
                    std::ostringstream message;
                    message << "FFN1 RTL GELU low chunk " << chunk << " error at cycle " << hw.cycles
                            << " entries=" << gelu_capture.entries()
                            << " output_count=" << hw.dut->ffn1_dbg_output_count
                            << " tile_drops=" << hw.dut->ffn1_dbg_tile_drops
                            << " chain_error=" << static_cast<unsigned>(hw.dut->ffn1_dbg_chain_error)
                            << " gelu_group=" << hw.dut->ffn1_dbg_gelu_row_group
                            << " gelu_pair=" << hw.dut->ffn1_dbg_gelu_pair_index
                            << " busy=" << static_cast<unsigned>(hw.dut->ffn1_busy);
                    throw std::runtime_error(message.str());
                }
            });
#ifdef FFN1_BACKPRESSURE_TRACE
            backpressure.finish();
#endif
            if (!chain_done || hw.dut->ffn1_dbg_output_count != 64 ||
                hw.dut->ffn1_dbg_tile_drops != 0)
                throw std::runtime_error("FFN1 RTL GELU low chunk count/drop mismatch");
            gelu_capture.dumpRaw("ffn1_rtl_raw_c" + std::to_string(chunk));
            intervals.push_back(Interval{"FFN1_GELU_c" + std::to_string(chunk), "gelu_rtl",
                                         task_start, hw.cycles});
            ffn1_lo_cycles[chunk] = hw.cycles - task_start;
        }

        // FFN1_hi is one continuous 35-row MXE job.  ACC/Q8.8 spill, GELU and
        // quantization follow it streaming; G Entries go to shared SRAM rather
        // than conflicting with the X1 values still being read from AB0.
        {
            GemmJob gemm(hw, intervals);
            const uint64_t task_start = hw.cycles;
            gemm.configure("FFN1_hi_stream", 35, 256, 64, 0, 0,
                           nullptr, ROW_MAJOR, nullptr, 32, 16);
            gelu_capture.configure(g_mx, 64, 0, 0, 72, true);
            scheduler.gemm = &gemm; scheduler.writer = nullptr; scheduler.quant = nullptr;
            scheduler.weight_fill = nullptr; scheduler.activation_fill = nullptr;
            hw.dut->ffn1_bias_base = B1_FP32;
            hw.dut->ffn1_g_sram_mode = 1;
            hw.dut->ffn1_g_sram_base = FFN1_G_SRAM_BASE;
            hw.dut->ffn1_row_group_base = 16;
            hw.dut->ffn1_dst_bank = 0;
            hw.dut->ffn1_dst_entry = 0;
            hw.dut->ffn1_entry_count = 72;
            hw.dut->ffn1_fill_enable = 0;
            hw.dut->ffn1_start_valid = 1;
            scheduler.step(); hw.dut->ffn1_start_valid = 0;
#ifdef FFN1_BACKPRESSURE_TRACE
            backpressure.begin("FFN1_hi_stream");
#endif
            bool chain_done = false;
            scheduler.runUntil([&]() { return gemm.done && gelu_capture.done() && chain_done; }, [&]() {
                gelu_capture.process();
#ifdef FFN1_BACKPRESSURE_TRACE
                backpressure.sample();
#endif
                if (hw.dut->ffn1_done_valid) chain_done = true;
                if (hw.dut->ffn1_error_valid) {
                    std::ostringstream message;
                    message << "FFN1_hi continuous stream error at cycle " << hw.cycles
                            << " entries=" << gelu_capture.entries()
                            << " output_count=" << hw.dut->ffn1_dbg_output_count
                            << " tile_drops=" << hw.dut->ffn1_dbg_tile_drops
                            << " raw_gelu=" << hw.dut->ffn1_dbg_gelu_row_group
                            << "/" << hw.dut->ffn1_dbg_gelu_pair_index;
                    throw std::runtime_error(message.str());
                }
            });
#ifdef FFN1_BACKPRESSURE_TRACE
            backpressure.finish();
#endif
            if (!chain_done || hw.dut->ffn1_dbg_output_count != 72 ||
                hw.dut->ffn1_dbg_tile_drops != 0)
                throw std::runtime_error("FFN1_hi continuous count/drop mismatch");
            for (int rg = 16; rg < 25; ++rg)
                gelu_capture.dumpRaw("ffn1_rtl_raw_rg" + std::to_string(rg), (rg - 16) * 8, 8);
            intervals.push_back(Interval{"FFN1_hi_GELU_G_to_SRAM", "gelu_rtl",
                                         task_start, hw.cycles});
            ffn1_hi_stream_cycles = hw.cycles - task_start;
        }

        // X1 has completely retired from AB0.  Reload G_hi as Entries 0..71;
        // this gives FFN2_hi a linear layout and removes its nine-way split too.
        PackedOperand g_hi;
        g_hi.lines = 35; g_hi.k = 256; g_hi.kblocks = 8;
        g_hi.fill_block_count = 288; g_hi.base = FFN1_G_SRAM_BASE;
        g_hi.blocks.resize(35 * 8);
        for (int row = 0; row < 35; ++row) for (int kb = 0; kb < 8; ++kb)
            g_hi.blocks[row * 8 + kb] = g_mx.blocks[(row + 64) * 8 + kb];
        FillJob g_hi_fill(hw, intervals);
        g_hi_fill.configure("G_hi_SRAM_to_AB0", g_hi, false, 0);
        hw.dut->activation_reuse_buffer_bank = 1;
        scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.quant = nullptr;
        scheduler.weight_fill = nullptr; scheduler.activation_fill = &g_hi_fill;
        const uint64_t fill_start = hw.cycles;
        scheduler.runUntil([&]() { return g_hi_fill.done; });
        ffn1_hi_ab0_fill_cycles = hw.cycles - fill_start;
        dumpPacked("g_mxfp8", g_mx);
        dumpPacked("w1_mxfp8", w1_mx); dumpPacked("w2_mxfp8", w2_mx);
#ifdef FFN1_BACKPRESSURE_TRACE
        backpressure.write(fullPath("ffn1_backpressure.json"));
#endif
        const uint64_t ffn1_quant_done_cycle = hw.cycles;
#else
        std::vector<GenericWriteJob*> ffn_writers;
        std::vector<QuantJob*> ffn_quants;
        std::vector<GemmJob*> ffn_gemms;
        std::vector<SoftwareGelu*> gelus;
        std::vector<uint64_t> chunk_start(4), chunk_end(4);
        const int rows[4] = {32, 32, 32, 3};
        const int row_offset[4] = {0, 32, 64, 96};
        const uint32_t source_base[4] = {FFN1_CHUNK0_BASE, FFN1_CHUNK1_BASE, FFN1_CHUNK0_BASE, FFN1_CHUNK1_BASE};
        for (int chunk = 0; chunk < 4; ++chunk) {
            GenericWriteJob* writer = new GenericWriteJob(hw, intervals);
            QuantJob* quant = new QuantJob(hw, intervals);
            GemmJob* gemm = new GemmJob(hw, intervals);
            SoftwareGelu* gelu = new SoftwareGelu(hw);
            ffn_writers.push_back(writer); ffn_quants.push_back(quant); ffn_gemms.push_back(gemm); gelus.push_back(gelu);
            chunk_start[chunk] = hw.cycles;
            writer->configure("FFN1_GELU_c" + std::to_string(chunk), source_base[chunk], rows[chunk] * 256 * 4);
            gemm->configure("FFN1_c" + std::to_string(chunk), rows[chunk], 256, 64, 0, 0,
                            writer, ROW_MAJOR, nullptr, row_offset[chunk] / 2);
            gelu->configure(writer, rows[chunk]);
            const bool stream_quant = chunk < 2;
            if (stream_quant)
                quant->configure("G_c" + std::to_string(chunk), Matrix(rows[chunk], 256), false,
                                 source_base[chunk], writer, false, 1, 0, chunk * 64);
            scheduler.gemm = gemm; scheduler.writer = writer; scheduler.quant = stream_quant ? quant : nullptr;
            scheduler.weight_fill = chunk == 0 ? &w2_fill : nullptr;
            hw.dut->ffn1_bias_base = B1_FP32; hw.dut->ffn1_start_valid = 1;
            scheduler.step(); hw.dut->ffn1_start_valid = 0;
            bool bias_done = false;
            scheduler.runUntil([&]() { return gemm->done && writer->done && bias_done && gelu->idle() &&
                (!stream_quant || quant->done) && (chunk != 0 || w2_fill.done); }, [&]() {
                gelu->process();
                if (hw.dut->ffn1_done_valid) bias_done = true;
                if (hw.dut->ffn1_error_valid) throw std::runtime_error("FFN1 bias stream error");
            });
            if (!bias_done || hw.dut->ffn1_dbg_output_count != static_cast<uint32_t>(rows[chunk] * 32))
                throw std::runtime_error("FFN1 bias output count mismatch");
            if (stream_quant) {
                quant->refreshExpected(gelu->output); quant->validateExpected();
                mergeBlocks(g_mx, quant->result, row_offset[chunk]);
            }
            dumpMatrix("ffn1_c" + std::to_string(chunk) + "_bias_fp32.bin", gelu->bias_output);
            dumpMatrix("ffn1_c" + std::to_string(chunk) + "_gelu_fp32.bin", gelu->output);
            chunk_end[chunk] = hw.cycles;
        }

        hw.dut->activation_reuse_buffer_bank = 1;
        for (int chunk = 2; chunk < 4; ++chunk) {
            QuantJob* quant = ffn_quants[chunk];
            quant->configure("G_c" + std::to_string(chunk), gelus[chunk]->output, false,
                             source_base[chunk], ffn_writers[chunk], false, 0, 0, (chunk - 2) * 64);
            scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.quant = quant; scheduler.weight_fill = nullptr;
            scheduler.runUntil([&]() { return quant->done; });
            quant->validateExpected();
            mergeBlocks(g_mx, quant->result, row_offset[chunk]);
        }
        dumpPacked("g_mxfp8", g_mx);
        dumpPacked("w1_mxfp8", w1_mx); dumpPacked("w2_mxfp8", w2_mx);
        const uint64_t ffn1_quant_done_cycle = hw.cycles;
#endif

        // LN2 uses X1 Q8.8 as residual and b2/gamma2/beta2.  Entries go to the
        // shared SRAM, so AB1(G_lo) and AB0(G_hi) remain read-only until use.
        hw.dut->n6_param_base = N6_PARAM2_BASE; hw.dut->n6_x_base = X1_Y_BASE;
        hw.dut->n6_y_dst_base = LN2_Y_BASE; hw.dut->n6_entry_dst_base = LN2_ENTRY_BASE;
        hw.dut->n6_entry_to_sram = 1; hw.dut->n6_dst_bank = 0;
        hw.dut->n6_start_valid = 1;
        const uint64_t ln2_start = hw.cycles;
        scheduler.quant = nullptr; scheduler.gemm = nullptr; scheduler.writer = nullptr; scheduler.weight_fill = nullptr;
        scheduler.step(); hw.dut->n6_start_valid = 0;
        scheduler.runUntil([&]() { return hw.dut->n6_params_ready; });
        N6Capture ln2;
        GemmJob ffn2_lo(hw, intervals);
        uint64_t ffn2_hi_issue_total = 0, ffn2_hi_stall_total = 0;
        bool ffn2_hi_all_done = false, ln2_done = false;
        ffn2_lo.configure("FFN2_lo", 64, 64, 256, 1, 1, nullptr, ROW_MAJOR, nullptr, 0, 0);
        scheduler.gemm = &ffn2_lo;
        scheduler.runUntil([&]() { return ffn2_lo.done; }, [&]() {
            ln2.process(hw);
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "FFN2_lo/LN2 error");
        });
        GemmJob ffn2_hi(hw, intervals);
        ffn2_hi.configure("FFN2_hi", 35, 64, 256, 0, 1, nullptr, ROW_MAJOR, nullptr, 0, 16);
        scheduler.gemm = &ffn2_hi;
        scheduler.runUntil([&]() { return ffn2_hi.done; }, [&]() {
            ln2.process(hw);
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "FFN2_hi/LN2 error");
        });
        scheduler.runUntil([&]() { return ln2_done && !hw.dut->n6_busy && ln2.entry_count == 50 &&
            hw.dut->n6_wb_entry_writes == 50 && hw.dut->n6_wb_y_writes == 800; }, [&]() {
            ln2.process(hw);
            if (hw.dut->n6_done_valid) ln2_done = true;
            if (hw.dut->n6_error_valid) throwFullN6Error(hw, "FFN2_hi/LN2/writeback error");
        });
        ffn2_hi_all_done = ffn2_hi.done;
        ffn2_hi_issue_total = ffn2_hi.stats.issue;
        ffn2_hi_stall_total = ffn2_hi.softmax_credit_stalls;
        checkN6Protocol(ln2, "LN2");
        const uint64_t full_done = hw.cycles;
        dumpN6Full("ln2", ln2);

        // Export accepted per-cycle traffic.  Buffer entries contain four lanes,
        // each with 32 B of codes and 1 B of scale (132 B per Entry).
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
        if (!traffic) throw std::runtime_error("failed to write traffic.csv");

        // Export actual scheduler job windows for the complete-Encoder swimlane.
        // These windows include waiting/backpressure; they are not utilization counters.
        std::ofstream timeline(fullPath("timeline.json"));
        timeline << "{\n  \"core_start\":" << core_start << ",\"core_end\":" << full_done << ",\n"
                 << "  \"stages\":[\n"
                 << "    {\"name\":\"Attention+AWc+residual1+LN1\",\"start\":" << core_start
                 << ",\"end\":" << ln1_done_cycle << "},\n"
                 << "    {\"name\":\"FFN1+bias+GELU+G_quant\",\"start\":" << ln1_done_cycle
                 << ",\"end\":" << ffn1_quant_done_cycle << "},\n"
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

        const bool pass = ffn2_lo.done && ffn2_hi_all_done && ln2_done &&
            hw.dut->ffn1_dbg_tile_drops == 0 && hw.dut->n6_dbg_tile_drops == 0 &&
            hw.max_read_bytes_per_cycle <= 32 && hw.max_write_bytes_per_cycle <= 32;
        std::ofstream json(output_path);
        json << std::setprecision(12) << "{\n"
             << "  \"status\":\"" << (pass ? "RTL_COMPLETE_PASS_PENDING_GOLDEN" : "FAIL") << "\",\n";
#ifdef ENCODER_GELU_RTL
        json << "  \"rtl_scope\":\"Attention, FFN1 MXE+ACC65/Q8.8+bias+GELU+signed-MXFP8, FFN2 ACC65, both residuals, LN1/LN2 and SRAM writeback\",\n"
             << "  \"gelu_model\":\"RTL Q8.8 LUT512/Q20, 8 lanes, II=1; no software GELU in the measured path\",\n";
#else
        json << "  \"rtl_scope\":\"Attention, FFN1 MXE+bias, G quantizer, FFN2 ACC65, both residuals, LN1/LN2 and SRAM writeback\",\n"
             << "  \"gelu_model\":\"software exact-erf on RTL bias FP32; 8 lanes, II=1, 4-cycle release latency; host wall time excluded\",\n";
#endif
        json << "  \"core_start_cycle\":" << core_start << ",\"ln1_done_cycle\":" << ln1_done_cycle
             << ",\"ffn1_quant_done_cycle\":" << ffn1_quant_done_cycle << ",\"ln2_start_cycle\":" << ln2_start
             << ",\"full_done_cycle\":" << full_done << ",\n"
             << "  \"attention_ln1_cycles\":" << ln1_done_cycle-core_start
             << ",\"ffn1_and_g_quant_cycles\":" << ffn1_quant_done_cycle-ln1_done_cycle
             << ",\"ffn2_ln2_cycles\":" << full_done-ln2_start
             << ",\"single_encoder_cycles\":" << full_done-core_start
             << ",\"single_encoder_microseconds_150mhz\":" << static_cast<double>(full_done-core_start)/150.0
             << ",\"initial_x_wq_start_cycle\":" << initial_x_wq_start
             << ",\"single_encoder_with_initial_x_wq_cycles\":" << full_done-initial_x_wq_start
             << ",\"single_encoder_with_initial_x_wq_microseconds_150mhz\":" << static_cast<double>(full_done-initial_x_wq_start)/150.0 << ",\n";
#ifdef ENCODER_GELU_RTL
        json << "  \"ffn1_lo_chunk_cycles\":[" << ffn1_lo_cycles[0] << "," << ffn1_lo_cycles[1] << "],\n"
             << "  \"ffn1_hi_stream_cycles\":" << ffn1_hi_stream_cycles << ",\n"
             << "  \"ffn1_hi_ab0_fill_cycles\":" << ffn1_hi_ab0_fill_cycles << ",\n"
             << "  \"ffn1_hi_compute_order\":\"continuous_16_to_24\",\n"
             << "  \"ffn1_hi_g_sram_base\":" << FFN1_G_SRAM_BASE << ",\n"
             << "  \"ffn1_hi_g_entries\":72,\n";
#else
        json << "  \"ffn1_chunk_cycles\":[" << chunk_end[0]-chunk_start[0] << "," << chunk_end[1]-chunk_start[1]
             << "," << chunk_end[2]-chunk_start[2] << "," << chunk_end[3]-chunk_start[3] << "],\n";
#endif
        json << "  \"ffn2_lo_issue\":" << ffn2_lo.stats.issue << ",\"ffn2_hi_issue\":" << ffn2_hi_issue_total
             << ",\"ffn2_lo_credit_stalls\":" << ffn2_lo.softmax_credit_stalls
             << ",\"ffn2_hi_credit_stalls\":" << ffn2_hi_stall_total << ",\n"
             << "  \"ln1_entries\":" << ln1.entry_count << ",\"ln2_entries\":" << ln2.entry_count
             << ",\"ln1_y_sram_writes\":400,\"ln2_entry_sram_writes\":" << hw.dut->n6_wb_entry_writes
             << ",\"total_y_sram_writes\":" << hw.dut->n6_wb_y_writes << ",\n"
             << "  \"core_read_bytes\":" << hw.read_bytes-core_read_start << ",\"core_write_bytes\":" << hw.write_bytes-core_write_start
             << ",\"max_shared_sram_read_bytes_per_cycle\":" << hw.max_read_bytes_per_cycle
             << ",\"max_shared_sram_write_bytes_per_cycle\":" << hw.max_write_bytes_per_cycle << "\n}\n";
        std::cout << "FULL_ENCODER RTL cycles: Attention+LN1=" << ln1_done_cycle-core_start
                  << " FFN1+G=" << ffn1_quant_done_cycle-ln1_done_cycle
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
