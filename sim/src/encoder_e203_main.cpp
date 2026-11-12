// End-to-end real-E203 2x2 Encoder simulation. Before CPU reset release this
// harness loads only ITCM firmware and the DTCM copy stream. The real CPU then
// writes every shared-SRAM operand through mem_icb; afterwards the harness is
// observation-only and every engine command comes from the task sequencer.
#include "Vencoder_e203_top.h"
#include "Vencoder_e203_top___024root.h"
#include "verilated.h"
#if VM_TRACE && VM_TRACE_SAIF
#include "verilated_saif_c.h"
#endif

#include <array>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr uint32_t DESCRIPTOR_BASE = 0x1000u;
constexpr uint32_t DESCRIPTOR_COUNT = 133;
constexpr uint32_t DESCRIPTOR_BYTES = DESCRIPTOR_COUNT * 128;

struct InitRecord {
    uint32_t addr = 0, strb = 0;
    std::array<uint32_t, 8> words{};
};

std::vector<InitRecord> loadPreload(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open preload image: " + path);
    std::vector<InitRecord> records;
    InitRecord record;
    while (in >> std::hex >> record.addr >> record.strb) {
        for (uint32_t& word : record.words) {
            if (!(in >> std::hex >> word)) throw std::runtime_error("truncated preload image");
        }
        records.push_back(record);
    }
    if (!in.eof()) throw std::runtime_error("malformed preload image");
    return records;
}

std::vector<uint32_t> buildDtcmStream(const std::vector<InitRecord>& records) {
    std::vector<uint32_t> stream;
    for (const InitRecord& record : records) {
        const bool full = record.strb == 0xFFFFFFFFu;
        if (!full && record.strb != 1u)
            throw std::runtime_error("DTCM stream supports only full records and one-byte scales");
        if (record.addr >= 0x80000u || (record.addr & 31u) != 0)
            throw std::runtime_error("invalid shared-SRAM preload address");
    }

    // Full records are emitted first. Scales are independent byte writes and
    // are packed in a second section; every write completes before doorbell.
    std::vector<InitRecord> full;
    for (const InitRecord& record : records) {
        if (record.strb == 0xFFFFFFFFu) full.push_back(record);
    }
    std::vector<InitRecord> residual;
    size_t index = 0;
    while (index < full.size()) {
        const InitRecord& record = full[index];
        size_t run = 1;
        while (index + run < full.size() &&
               full[index + run].addr == record.addr + run * 32u) ++run;
        while (run >= 16) {
            // Type 2: one header followed by sixteen contiguous 32-byte records.
            stream.push_back(0xA0000000u | full[index].addr | 2u);
            for (size_t block = 0; block < 16; ++block) {
                const auto& words = full[index + block].words;
                stream.insert(stream.end(), words.begin(), words.end());
            }
            index += 16;
            run -= 16;
        }
        residual.insert(residual.end(), full.begin() + index, full.begin() + index + run);
        index += run;
    }

    index = 0;
    while (index < residual.size()) {
        const InitRecord& record = residual[index];
        size_t run = 1;
        while (index + run < residual.size() &&
               residual[index + run].addr == record.addr + run * 128u) ++run;
        while (run >= 16) {
            // Type 4: sixteen packed 32-byte records with 128-byte destinations.
            stream.push_back(0xA0000000u | residual[index].addr | 4u);
            for (size_t block = 0; block < 16; ++block) {
                const auto& words = residual[index + block].words;
                stream.insert(stream.end(), words.begin(), words.end());
            }
            index += 16;
            run -= 16;
        }
        for (size_t block = 0; block < run; ++block) {
            const InitRecord& single = residual[index + block];
            stream.push_back(0xA0000000u | single.addr);
            stream.insert(stream.end(), single.words.begin(), single.words.end());
        }
        index += run;
    }

    std::vector<InitRecord> scales;
    for (const InitRecord& record : records) {
        if (record.strb == 1u) scales.push_back(record);
    }
    index = 0;
    while (index < scales.size()) {
        const InitRecord& record = scales[index];
        size_t run = 1;
        while (index + run < scales.size() &&
               scales[index + run].addr == record.addr + run * 128u) ++run;
        while (run >= 16) {
            // Type 3: sixteen scales packed into sixteen bytes. Their shared-
            // SRAM destinations have a fixed 128-byte stride (Entry scale slot).
            stream.push_back(0xA0000000u | scales[index].addr | 3u);
            for (size_t word = 0; word < 4; ++word) {
                uint32_t packed = 0;
                for (size_t byte = 0; byte < 4; ++byte) {
                    const size_t scale = word * 4 + byte;
                    packed |= (scales[index + scale].words[0] & 0xFFu) << (byte * 8);
                }
                stream.push_back(packed);
            }
            index += 16;
            run -= 16;
        }
        for (size_t scale = 0; scale < run; ++scale) {
            const InitRecord& single = scales[index + scale];
            stream.push_back(0xA0000000u | single.addr | 1u);
            stream.push_back(single.words[0] & 0xFFu);
        }
        index += run;
    }
    return stream;
}

uint64_t expectedSramWrites(const std::vector<InitRecord>& records) {
    uint64_t count = 0;
    for (const InitRecord& record : records)
        count += record.strb == 0xFFFFFFFFu ? 8u : 1u;
    return count;
}

std::vector<uint32_t> loadWords(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open word image: " + path);
    std::vector<uint32_t> words;
    uint32_t word = 0;
    while (in >> std::hex >> word) words.push_back(word);
    if (!in.eof()) throw std::runtime_error("malformed word image: " + path);
    return words;
}

std::vector<std::string> loadLines(const std::string& path) {
    std::ifstream in(path);
    if (!in) throw std::runtime_error("cannot open baseline: " + path);
    std::vector<std::string> lines;
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (!line.empty()) lines.push_back(line);
    }
    return lines;
}

std::string hex16(uint16_t value) {
    std::ostringstream out;
    out << std::hex << std::setw(4) << std::setfill('0') << value;
    return out.str();
}

struct N6Capture {
    std::array<bool, 1600> y_seen{};
    std::array<bool, 100> entry_seen{};
    std::vector<uint16_t> y = std::vector<uint16_t>(100 * 64, 0);
    std::array<std::array<uint32_t, 16>, 100> entry_data{};
    std::array<uint32_t, 100> entry_scale{};
    uint64_t y_count = 0, entry_count = 0;
};

struct PackCapture {
    std::array<std::array<uint32_t, 16>, 128> data{};
    std::array<uint32_t, 128> scale{};
    std::array<bool, 128> seen{};
    uint64_t count = 0;
};

class Simulation {
public:
    Vencoder_e203_top dut;
    uint64_t cycles = 0;
    uint64_t boot_base = 0, doorbell_cycle = 0, core_start_cycle = 0;
    uint64_t done_cycle = 0, complete_cycle = 0;
    bool doorbell_seen = false, core_start_seen = false, done_seen = false;
    uint64_t descriptor_reads = 0;
    uint64_t cpu_sram_writes = 0, copy_first_write_cycle = 0, copy_last_write_cycle = 0;
    N6Capture ln1, ln2;
    PackCapture q_pack, k_pack, v_pack;
    std::array<std::array<uint8_t, 66>, 200> p_entries{};
    std::array<bool, 200> p_entry_seen{};
    uint64_t p_entry_count = 0;
    std::array<std::array<uint32_t, 16>, 100> a_entry_data{};
    std::array<uint32_t, 100> a_entry_scale{};
    std::array<bool, 100> a_entry_seen{};
    uint64_t a_entry_count = 0;
    uint64_t writer_tag_mismatches = 0;
    std::array<uint8_t, 99 * 64 * 4> q_fp32{};
    std::array<uint8_t, 99 * 64 * 4> k_fp32{};
    std::array<std::array<uint32_t, 16>, 400> g_entry_data{};
    std::array<uint32_t, 400> g_entry_scale{};
    std::array<bool, 400> g_entry_seen{};
#if VM_TRACE && VM_TRACE_SAIF
    VerilatedSaifC* saif_ = nullptr;
#endif

    void dumpSaif() {
#if VM_TRACE && VM_TRACE_SAIF
        saif_->dump(Verilated::time());
#endif
    }

    Simulation() {
#if VM_TRACE && VM_TRACE_SAIF
        const char* saif_path = std::getenv("ENCODER_SAIF_FILE");
        if (!saif_path) throw std::runtime_error("SAIF build requires ENCODER_SAIF_FILE");
        saif_ = new VerilatedSaifC;
        Verilated::traceEverOn(true);
        dut.trace(saif_, 99);
        saif_->open(saif_path);
        if (!saif_->isOpen()) throw std::runtime_error("cannot open SAIF output");
#endif
        dut.clk = 0;
        dut.rst_n = 0;
        dut.cpu_rst_n = 0;
        dut.tb_init_valid = 0;
        dut.tb_init_addr = 0;
        dut.tb_init_strb = 0;
        for (unsigned lane = 0; lane < 8; ++lane) dut.tb_init_data[lane] = 0;
        for (int i = 0; i < 2; ++i) tick(false);
        dut.cpu_rst_n = 1;
        for (int i = 0; i < 4; ++i) tick(false);
        dut.cpu_rst_n = 0;
        dut.eval();
        for (int i = 0; i < 2; ++i) tick(false);
        dut.rst_n = 1;
        for (int i = 0; i < 2; ++i) tick(false);
    }

    ~Simulation() {
        dut.final();
#if VM_TRACE && VM_TRACE_SAIF
        saif_->close();
        delete saif_;
#endif
    }

    void processN6(N6Capture& capture, const std::string& name) {
        if (dut.n6_dbg_y_valid) {
            const unsigned rg = dut.n6_dbg_y_row_group;
            const unsigned pair = dut.n6_dbg_y_pair_index;
            const unsigned tag = rg * 32 + pair;
            if (rg >= 50 || pair >= 32 || capture.y_seen[tag])
                throw std::runtime_error(name + " Y duplicate/out-of-range tag");
            capture.y_seen[tag] = true;
            for (unsigned lane = 0; lane < 4; ++lane) {
                const unsigned index = (rg * 2 + lane / 2) * 64 + pair * 2 + lane % 2;
                capture.y[index] = (dut.n6_dbg_y_data >> (lane * 16)) & 0xFFFFu;
            }
            ++capture.y_count;
        }
        if (dut.n6_dbg_fill_valid) {
            const unsigned entry = dut.n6_dbg_fill_entry;
            if (entry >= 100 || capture.entry_seen[entry])
                throw std::runtime_error(name + " Entry duplicate/out-of-range tag");
            capture.entry_seen[entry] = true;
            for (unsigned word = 0; word < 16; ++word)
                capture.entry_data[entry][word] = dut.n6_dbg_fill_data[word];
            capture.entry_scale[entry] = dut.n6_dbg_fill_scale;
            ++capture.entry_count;
        }
    }

    void observe() {
        if (dut.dbg_cpu_sram_wr_pulse) {
            if (cpu_sram_writes == 0) copy_first_write_cycle = cycles;
            copy_last_write_cycle = cycles;
            ++cpu_sram_writes;
        }
        if (dut.seq_error && !done_seen) {
            std::ostringstream message;
            const auto* r = dut.rootp;
            message << "sequencer error code=" << static_cast<unsigned>(dut.seq_error_code)
                    << " stage=" << static_cast<unsigned>(dut.seq_stage)
                    << " pc=0x" << std::hex << dut.inspect_pc << std::dec
                    << " desc_reads=" << descriptor_reads
                    << " cycle=" << cycles
                    << " gemm_issue=" << dut.dbg_gemm_issue
                    << " gemm_received=" << dut.dbg_gemm_received
                    << " writer=" << dut.dbg_writer_completed
                    << " quant=" << dut.dbg_quant_completed
                    << " ffn_outputs=" << r->encoder_e203_top__DOT__ffn1_dbg_output_count
                    << " ffn_drops=" << dut.ffn1_dbg_tile_drops
                    << " n6_y=" << dut.n6_wb_y_writes
                    << " n6_entries=" << dut.n6_wb_entry_writes
                    << " sm_fmt_switch=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__error_format_switch)
                    << " sm_fmt_result=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__error_result_format)
                    << " sm_s_proto=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__s_protocol_error)
                    << " sm_tile_max=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__tile_max_protocol_error)
                    << " sm_block=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__block_protocol_error)
                    << " sm_entry=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__entry_protocol_error)
                    << " sm_work_group=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_entry_packer__DOT__work_group)
                    << " sm_expected_group=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_entry_packer__DOT__expected_group)
                    << " sm_work_block=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_entry_packer__DOT__work_block)
                    << " sm_expected_block=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_entry_packer__DOT__expected_block)
                    << " sm_work_last=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_entry_packer__DOT__work_last)
                    << " sm_bank_error=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__activation_active_bank_error);
            throw std::runtime_error(message.str());
        }
        if (dut.doorbell_pulse) {
            if (doorbell_seen) throw std::runtime_error("duplicate E203 doorbell");
            doorbell_seen = true;
            doorbell_cycle = cycles;
            std::cout << "E203_DOORBELL cycle=" << cycles << "\n";
        }
        if (dut.core_start_pulse) {
            core_start_seen = true;
            core_start_cycle = cycles;
            std::cout << "E203_CORE_START cycle=" << cycles << "\n";
        }
        if (dut.seq_done && !done_seen) {
            done_seen = true;
            done_cycle = cycles;
            std::cout << "E203_SEQUENCER_DONE cycle=" << cycles
                      << " core_cycles=" << dut.core_cycles
                      << " doorbell_cycles=" << dut.doorbell_cycles << "\n";
        }
        if (dut.dbg_p_fill_valid) {
            if (p_entry_count >= 200 || p_entry_seen[p_entry_count])
                throw std::runtime_error("Softmax Entry duplicate/out-of-range count");
            const unsigned entry = p_entry_count;
            p_entry_seen[entry] = true;
            for (unsigned byte = 0; byte < 64; ++byte)
                p_entries[entry][byte] = (dut.dbg_softmax_fill_data[byte / 4] >>
                                          ((byte % 4) * 8)) & 0xFFu;
            for (unsigned lane = 0; lane < 2; ++lane)
                p_entries[entry][64 + lane] = (dut.dbg_softmax_fill_scale >> (lane * 8)) & 0xFFu;
            ++p_entry_count;
        }
        const auto* r = dut.rootp;
        if ((dut.seq_stage == 1 || dut.seq_stage == 2) &&
            r->encoder_e203_top__DOT__seq_wr_valid &&
            r->encoder_e203_top__DOT__seq_wr_ready) {
            const uint32_t base = dut.seq_stage == 1 ? 0x20000u : 0x28000u;
            auto& image = dut.seq_stage == 1 ? q_fp32 : k_fp32;
            const uint32_t addr = r->encoder_e203_top__DOT__seq_wr_addr;
            const uint32_t strb = r->encoder_e203_top__DOT__seq_wr_strb;
            if (strb != 0 && (addr < base || addr + 32 > base + image.size())) {
                std::ostringstream message;
                message << "Q/K FP32 writer address out of range stage=" << dut.seq_stage
                        << " addr=0x" << std::hex << addr << " base=0x" << base
                        << " writer_base=0x" << r->encoder_e203_top__DOT__u_task_sequencer__DOT__writer_base
                        << " cycle=" << std::dec << cycles;
                throw std::runtime_error(message.str());
            }
            for (unsigned byte = 0; byte < 32; ++byte) {
                if (((strb >> byte) & 1u) == 0) continue;
                const uint32_t word = r->encoder_e203_top__DOT__seq_wr_data[byte / 4];
                image[addr - base + byte] = (word >> ((byte % 4) * 8)) & 0xFFu;
            }
        }
        if (r->encoder_e203_top__DOT__u_task_sequencer__DOT__tag_pop) {
            const unsigned ptr = r->encoder_e203_top__DOT__u_task_sequencer__DOT__tag_read_ptr;
            const unsigned expected_rg = r->encoder_e203_top__DOT__u_task_sequencer__DOT__tag_rg_fifo[ptr];
            const unsigned actual_rg = (r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__fp32_meta_d2 >> 15) & 0x3F;
            if (expected_rg != actual_rg) {
                if (writer_tag_mismatches < 12)
                    std::cout << "WRITER_TAG_MISMATCH stage=" << static_cast<unsigned>(dut.seq_stage)
                              << " fifo_rg=" << expected_rg << " mxe_rg=" << actual_rg
                              << " cycle=" << cycles << "\n";
                ++writer_tag_mismatches;
            }
        }
        if (dut.seq_stage >= 2 && dut.seq_stage <= 4 &&
            r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_valid) {
            PackCapture& capture = dut.seq_stage == 2 ? q_pack : (dut.seq_stage == 3 ? k_pack : v_pack);
            const unsigned entry = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_entry;
            if (entry >= 128 || capture.seen[entry])
                throw std::runtime_error("Q/K/V Entry duplicate/out-of-range tag");
            capture.seen[entry] = true;
            for (unsigned word = 0; word < 16; ++word)
                capture.data[entry][word] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_data[word];
            capture.scale[entry] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_scale;
            ++capture.count;
        }
        if ((dut.seq_stage == 7 || dut.seq_stage == 8) &&
            r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_valid &&
            !r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_is_weight) {
            const unsigned physical = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_entry;
            const unsigned entry = physical + (dut.seq_stage == 8 ? 64 : 0);
            if (entry >= 100 || a_entry_seen[entry])
                throw std::runtime_error("A Entry duplicate/out-of-range tag");
            a_entry_seen[entry] = true;
            for (unsigned word = 0; word < 16; ++word)
                a_entry_data[entry][word] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_data[word];
            a_entry_scale[entry] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_scale;
            ++a_entry_count;
        }
        const uint32_t activation_source = r->encoder_e203_top__DOT__activation_src_base;
        if (activation_source >= 0x38000u && activation_source < 0x51000u &&
            r->encoder_e203_top__DOT__u_engine__DOT__activation_fill_valid) {
            const unsigned entry = (activation_source - 0x38000u) / 256u +
                r->encoder_e203_top__DOT__u_engine__DOT__activation_fill_entry;
            if (entry >= 400 || g_entry_seen[entry])
                throw std::runtime_error("G Entry duplicate/out-of-range tag");
            g_entry_seen[entry] = true;
            for (unsigned word = 0; word < 16; ++word)
                g_entry_data[entry][word] = r->encoder_e203_top__DOT__u_engine__DOT__activation_fill_data[word];
            g_entry_scale[entry] = r->encoder_e203_top__DOT__u_engine__DOT__activation_fill_scale;
        }
        const uint32_t n6_params = r->encoder_e203_top__DOT__n6_param_base;
        if (n6_params == 0x7d000) processN6(ln1, "LN1");
        else if (n6_params == 0x7d400) processN6(ln2, "LN2");
    }

    bool tick(bool monitor = true) {
        dut.clk = 0;
        dut.eval();
        dumpSaif();
        Verilated::timeInc(3333);
        const bool init_accepted = dut.tb_init_valid && dut.tb_init_ready;
        if (monitor) {
            if (dut.dbg_desc_rd_valid && dut.dbg_desc_rd_ready) {
                const uint32_t addr = dut.dbg_desc_rd_addr;
                if (addr < DESCRIPTOR_BASE || addr >= DESCRIPTOR_BASE + DESCRIPTOR_BYTES ||
                    (addr & 31u)) {
                    std::ostringstream message;
                    message << "descriptor read outside shared-SRAM window addr=0x"
                            << std::hex << addr << " stage=" << static_cast<unsigned>(dut.seq_stage);
                    throw std::runtime_error(message.str());
                }
                ++descriptor_reads;
            }
            observe();
        }
        dut.clk = 1;
        dut.eval();
        dumpSaif();
        Verilated::timeInc(3334);
        ++cycles;
        return init_accepted;
    }

    void initWrite(const InitRecord& record) {
        dut.tb_init_addr = record.addr;
        dut.tb_init_strb = record.strb;
        for (unsigned lane = 0; lane < 8; ++lane) dut.tb_init_data[lane] = record.words[lane];
        dut.tb_init_valid = 1;
        unsigned guard = 0;
        while (!tick(false)) {
            if (++guard > 200) throw std::runtime_error("E203 shared-SRAM preload timeout");
        }
        dut.tb_init_valid = 0;
        dut.tb_init_strb = 0;
    }

    void loadFirmware(const std::vector<uint32_t>& firmware) {
        if (firmware.empty() || firmware.size() > 8192 * 2)
            throw std::runtime_error("invalid E203 firmware size");
        auto& itcm = dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_itcm_ram__DOT__u_e203_itcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__mem_r;
        for (size_t index = 0; index < firmware.size(); ++index) {
            const uint64_t shift = (index % 2) * 32;
            const uint64_t mask = static_cast<uint64_t>(0xFFFFFFFFu) << shift;
            itcm[index / 2] = (itcm[index / 2] & ~mask) |
                              (static_cast<uint64_t>(firmware[index]) << shift);
        }
    }

    void loadDtcm(const std::vector<uint32_t>& stream) {
        if (stream.empty() || stream.size() > 32768)
            throw std::runtime_error("DTCM copy stream exceeds the configured 128 KiB");
        auto& dtcm = dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_dtcm_ram__DOT__u_e203_dtcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__mem_r;
        for (size_t index = 0; index < stream.size(); ++index) dtcm[index] = stream[index];
    }

    void releaseCpu() {
        if (dut.tb_init_valid) throw std::runtime_error("preload still active at CPU release");
        boot_base = cycles;
        dut.cpu_rst_n = 1;
    }

    void dumpN6(const std::string& directory, const std::string& prefix,
                const N6Capture& capture) const {
        std::ofstream y_out(directory + "/" + prefix + "_y_q88.hex");
        for (uint16_t value : capture.y) y_out << hex16(value) << '\n';
        std::ofstream data_out(directory + "/" + prefix + "_entry_data.hex");
        std::ofstream scale_out(directory + "/" + prefix + "_entry_scale.hex");
        for (unsigned entry = 0; entry < 100; ++entry) {
            data_out << std::hex << std::setw(8) << std::setfill('0');
            for (int word = 15; word >= 0; --word)
                data_out << std::setw(8) << capture.entry_data[entry][word];
            data_out << '\n';
            scale_out << std::hex << std::setw(8) << std::setfill('0')
                      << capture.entry_scale[entry] << '\n';
        }
        if (!y_out || !data_out || !scale_out)
            throw std::runtime_error("failed to dump E203 " + prefix + " outputs");
    }

    void dumpOutputs(const std::string& directory) const {
        dumpN6(directory, "ln1", ln1);
        dumpN6(directory, "ln2", ln2);
        auto dump_pack = [&](const std::string& name, const PackCapture& capture) {
            std::ofstream data(directory + "/" + name + "_entry_data.hex");
            std::ofstream scale(directory + "/" + name + "_entry_scale.hex");
            for (unsigned entry = 0; entry < capture.count; ++entry) {
                data << std::hex << std::setw(8) << std::setfill('0');
                for (int word = 15; word >= 0; --word) data << std::setw(8) << capture.data[entry][word];
                data << '\n';
                scale << std::hex << std::setw(8) << std::setfill('0') << capture.scale[entry] << '\n';
            }
            if (!data || !scale) throw std::runtime_error("failed to dump E203 " + name + " Entries");
        };
        dump_pack("q", q_pack);
        dump_pack("k", k_pack);
        dump_pack("v", v_pack);
        std::ofstream g_data(directory + "/g_entry_data.hex");
        std::ofstream g_scale(directory + "/g_entry_scale.hex");
        for (unsigned entry = 0; entry < 400; ++entry) {
            g_data << std::hex << std::setw(8) << std::setfill('0');
            for (int word = 15; word >= 0; --word) g_data << std::setw(8) << g_entry_data[entry][word];
            g_data << '\n';
            g_scale << std::hex << std::setw(8) << std::setfill('0') << g_entry_scale[entry] << '\n';
        }
        std::ofstream q_out(directory + "/q_fp32.bin", std::ios::binary);
        std::ofstream k_out(directory + "/k_fp32.bin", std::ios::binary);
        q_out.write(reinterpret_cast<const char*>(q_fp32.data()), q_fp32.size());
        k_out.write(reinterpret_cast<const char*>(k_fp32.data()), k_fp32.size());
        std::ofstream p_out(directory + "/p_entries.bin", std::ios::binary);
        for (const auto& entry : p_entries)
            p_out.write(reinterpret_cast<const char*>(entry.data()), entry.size());
        std::ofstream a_data(directory + "/a_entry_data.hex");
        std::ofstream a_scale(directory + "/a_entry_scale.hex");
        for (unsigned entry = 0; entry < 100; ++entry) {
            a_data << std::hex << std::setw(8) << std::setfill('0');
            for (int word = 15; word >= 0; --word)
                a_data << std::setw(8) << a_entry_data[entry][word];
            a_data << '\n';
            a_scale << std::hex << std::setw(8) << std::setfill('0') << a_entry_scale[entry] << '\n';
        }
        if (!p_out || !a_data || !a_scale) throw std::runtime_error("failed to dump E203 attention outputs");
    }
};

uint64_t compareLines(const std::vector<std::string>& actual,
                      const std::vector<std::string>& expected, size_t count,
                      const std::string& name) {
    if (actual.size() < count || expected.size() < count)
        throw std::runtime_error(name + " baseline/output too short");
    uint64_t mismatches = 0;
    for (size_t index = 0; index < count; ++index) {
        if (actual[index] != expected[index]) {
            if (mismatches < 8) {
                std::cerr << "MISMATCH " << name << " index=" << index
                          << " actual=" << actual[index] << " expected=" << expected[index] << "\n";
            }
            ++mismatches;
        }
    }
    return mismatches;
}

bool allSeen(const N6Capture& capture) {
    for (bool seen : capture.y_seen) if (!seen) return false;
    for (bool seen : capture.entry_seen) if (!seen) return false;
    return true;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string image_dir = argc > 1 ? argv[1] : "results/e203_image";
    const std::string baseline_dir = argc > 2 ? argv[2] : "results/encoder_full";
    const std::string output_dir = argc > 3 ? argv[3] : "results/e203_run";
    const char* timeout_env = std::getenv("E203_MAX_CYCLES");
    const uint64_t max_cycles = timeout_env ? std::strtoull(timeout_env, nullptr, 0) : 2000000;
    try {
        const auto preload = loadPreload(image_dir + "/e203_sram_preload.hex");
        const auto dtcm_stream = buildDtcmStream(preload);
        const auto firmware = loadWords("firmware/e203_firmware.hex");
        Simulation sim;
        sim.loadFirmware(firmware);
        sim.loadDtcm(dtcm_stream);
        std::ofstream stream_out(output_dir + "/e203_dtcm_stream.hex");
        stream_out << std::hex << std::setfill('0');
        for (uint32_t word : dtcm_stream) stream_out << std::setw(8) << word << '\n';
        if (!stream_out) throw std::runtime_error("failed to dump DTCM copy stream");
        std::cout << "E203_DTCM_PRELOAD_PASS records=" << preload.size()
                  << " stream_words=" << dtcm_stream.size()
                  << " stream_bytes=" << dtcm_stream.size() * 4
                  << " expected_sram_writes=" << expectedSramWrites(preload)
                  << " firmware_words=" << firmware.size() << " cycles=" << sim.cycles << "\n";
        sim.releaseCpu();
        uint64_t boot_cycles = 0;
        unsigned previous_stage = 0;
        while (!sim.dut.complete_accepted && boot_cycles < max_cycles) {
            sim.tick();
            ++boot_cycles;
            if (sim.dut.seq_stage != previous_stage) {
                previous_stage = sim.dut.seq_stage;
                std::cout << "E203_STAGE " << previous_stage << " cycle=" << sim.cycles << "\n";
            }
        }
        if (!sim.dut.complete_accepted) {
            std::ostringstream message;
            message << "E203 timeout boot_cycles=" << boot_cycles
                    << " stage=" << static_cast<unsigned>(sim.dut.seq_stage)
                    << " busy=" << static_cast<unsigned>(sim.dut.seq_busy)
                    << " done=" << static_cast<unsigned>(sim.dut.seq_done)
                    << " gemm_issue=" << sim.dut.dbg_gemm_issue
                    << " gemm_received=" << sim.dut.dbg_gemm_received
                    << " writer=" << sim.dut.dbg_writer_completed
                    << " writer_available=" << sim.dut.dbg_writer_available
                    << " quant_submitted=" << sim.dut.dbg_quant_submitted
                    << " quant=" << sim.dut.dbg_quant_completed
                    << " quant_total=" << sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__quant_total_requests
                    << " pack_started=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__quant_pack_started)
                    << " pack_done=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__quant_pack_done)
                    << " ln1_y=" << sim.ln1.y_count << " ln1_entries=" << sim.ln1.entry_count
                    << " ln2_y=" << sim.ln2.y_count << " ln2_entries=" << sim.ln2.entry_count
                    << " p_entries=" << sim.p_entry_count << " a_entries=" << sim.a_entry_count
                    << " n6_busy=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__n6_busy)
                    << " n6_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__n6_done_flag)
                    << " gemm_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__gemm_done_flag)
                    << " writer_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__writer_done_flag)
                    << " quant_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__quant_done_flag)
                    << " weight_fill_done=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__weight_fill_done)
                    << " p_lo_ready=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__softmax_p_lo_ready)
                    << " p_hi_ready=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__softmax_p_hi_ready);
            throw std::runtime_error(message.str());
        }
        sim.complete_cycle = sim.cycles;
        const uint32_t completion_status = sim.dut.complete_write_data;
        const bool status_ok = (completion_status & 2u) && !(completion_status & 4u);
        bool counts_ok = sim.doorbell_seen && sim.core_start_seen && sim.done_seen &&
            sim.cpu_sram_writes == expectedSramWrites(preload) &&
            sim.descriptor_reads == DESCRIPTOR_COUNT * 4 &&
            sim.ln1.y_count == 1600 && sim.ln1.entry_count == 100 &&
            sim.ln2.y_count == 1600 && sim.ln2.entry_count == 100 &&
            sim.p_entry_count == 200 && sim.a_entry_count == 100 &&
            sim.dut.n6_wb_y_writes == 800 && sim.dut.n6_wb_entry_writes == 200 &&
            sim.dut.n6_dbg_tile_drops == 0 && sim.dut.ffn1_dbg_tile_drops == 0 &&
            allSeen(sim.ln1) && allSeen(sim.ln2);
        for (bool seen : sim.p_entry_seen) counts_ok = counts_ok && seen;
        for (bool seen : sim.a_entry_seen) counts_ok = counts_ok && seen;
        if (!counts_ok) {
            std::ostringstream message;
            message << "E203 output count/protocol acceptance failed"
                    << " ln1_y=" << sim.ln1.y_count << " ln1_entries=" << sim.ln1.entry_count
                    << " a_entries=" << sim.a_entry_count << " ln2_y=" << sim.ln2.y_count
                    << " ln2_entries=" << sim.ln2.entry_count << " p_entries=" << sim.p_entry_count
                    << " descriptors=" << sim.descriptor_reads
                    << " cpu_sram_writes=" << sim.cpu_sram_writes
                    << " expected_sram_writes=" << expectedSramWrites(preload)
                    << " n6_y_writes=" << sim.dut.n6_wb_y_writes
                    << " n6_entry_writes=" << sim.dut.n6_wb_entry_writes;
            throw std::runtime_error(message.str());
        }
        sim.dumpOutputs(output_dir);

        const uint64_t ln1_y_mismatch = compareLines(loadLines(output_dir + "/ln1_y_q88.hex"),
            loadLines(baseline_dir + "/ln1_y_q88.hex"), 6400, "ln1_y_q88");
        const uint64_t ln1_data_mismatch = compareLines(loadLines(output_dir + "/ln1_entry_data.hex"),
            loadLines(baseline_dir + "/ln1_entry_data.hex"), 100, "ln1_entry_data");
        const uint64_t ln1_scale_mismatch = compareLines(loadLines(output_dir + "/ln1_entry_scale.hex"),
            loadLines(baseline_dir + "/ln1_entry_scale.hex"), 100, "ln1_entry_scale");
        const uint64_t y_mismatch = compareLines(loadLines(output_dir + "/ln2_y_q88.hex"),
            loadLines(baseline_dir + "/ln2_y_q88.hex"), 6400, "ln2_y_q88");
        const uint64_t data_mismatch = compareLines(loadLines(output_dir + "/ln2_entry_data.hex"),
            loadLines(baseline_dir + "/ln2_entry_data.hex"), 100, "ln2_entry_data");
        const uint64_t scale_mismatch = compareLines(loadLines(output_dir + "/ln2_entry_scale.hex"),
            loadLines(baseline_dir + "/ln2_entry_scale.hex"), 100, "ln2_entry_scale");
        const uint64_t mismatches = ln1_y_mismatch + ln1_data_mismatch + ln1_scale_mismatch +
                                    y_mismatch + data_mismatch + scale_mismatch;
        const bool pass = status_ok && counts_ok && mismatches == 0;
        const uint64_t boot_to_doorbell = sim.doorbell_cycle - sim.boot_base;
        const uint64_t copy_span = sim.copy_last_write_cycle - sim.copy_first_write_cycle + 1;

        std::ofstream json(output_dir + "/summary.json");
        json << std::setprecision(12) << "{\n"
             << "  \"status\":\"" << (pass ? "E203_RTL_ENCODER_2X2_PASS" : "FAIL") << "\",\n"
             << "  \"configuration\":\"2 MXE x 2 lane, 133 shared-SRAM descriptors, DTCM firmware copy\",\n"
             << "  \"control_path\":\"real E203 DTCM copy -> 32-bit mem ICB -> shared SRAM; custom-3 NICE -> task sequencer\",\n"
             << "  \"dtcm_kib\":128,\"dtcm_stream_words\":" << dtcm_stream.size()
             << ",\"dtcm_stream_bytes\":" << dtcm_stream.size() * 4
             << ",\"cpu_sram_writes\":" << sim.cpu_sram_writes << ",\n"
             << "  \"copy_first_write_cycle\":" << sim.copy_first_write_cycle
             << ",\"copy_last_write_cycle\":" << sim.copy_last_write_cycle
             << ",\"copy_first_to_last_cycles\":" << copy_span
             << ",\"boot_to_doorbell_cycles\":" << boot_to_doorbell << ",\n"
             << "  \"firmware_words\":" << firmware.size() << ",\"preload_records\":" << preload.size() << ",\n"
             << "  \"descriptor_count\":" << DESCRIPTOR_COUNT
             << ",\"descriptor_reads\":" << sim.descriptor_reads << ",\n"
             << "  \"doorbell_cycle\":" << sim.doorbell_cycle
             << ",\"core_start_cycle\":" << sim.core_start_cycle
             << ",\"done_cycle\":" << sim.done_cycle
             << ",\"complete_cycle\":" << sim.complete_cycle << ",\n"
             << "  \"doorbell_to_done_cycles\":" << sim.done_cycle - sim.doorbell_cycle
             << ",\"core_cycles\":" << sim.dut.core_cycles
             << ",\"boot_to_complete_cycles\":" << sim.complete_cycle - sim.boot_base << ",\n"
             << "  \"doorbell_to_done_microseconds_150mhz\":" <<
                    static_cast<double>(sim.done_cycle - sim.doorbell_cycle) / 150.0
             << ",\"core_microseconds_150mhz\":" << static_cast<double>(sim.dut.core_cycles) / 150.0
             << ",\"boot_to_complete_microseconds_150mhz\":" <<
                    static_cast<double>(sim.complete_cycle - sim.boot_base) / 150.0
             << ",\"boot_to_doorbell_microseconds_150mhz\":" <<
                    static_cast<double>(boot_to_doorbell) / 150.0
             << ",\"copy_first_to_last_microseconds_150mhz\":" <<
                    static_cast<double>(copy_span) / 150.0 << ",\n"
             << "  \"ln1_y_values_compared\":6400,\"ln1_entries_compared\":100,\n"
             << "  \"ln1_y_mismatches\":" << ln1_y_mismatch
             << ",\"ln1_entry_data_mismatches\":" << ln1_data_mismatch
             << ",\"ln1_entry_scale_mismatches\":" << ln1_scale_mismatch << ",\n"
             << "  \"ln2_y_values_compared\":6400,\"ln2_entries_compared\":100,\n"
             << "  \"ln2_y_mismatches\":" << y_mismatch
             << ",\"ln2_entry_data_mismatches\":" << data_mismatch
             << ",\"ln2_entry_scale_mismatches\":" << scale_mismatch << ",\n"
             << "  \"softmax_entries\":" << sim.p_entry_count
             << ",\"a_entries\":" << sim.a_entry_count << ",\n"
             << "  \"completion_status\":" << completion_status << "\n}\n";
        std::cout << "E203_CYCLES boot_to_doorbell=" << boot_to_doorbell
                  << " copy_first_to_last=" << copy_span
                  << " cpu_sram_writes=" << sim.cpu_sram_writes
                  << " doorbell_to_done=" << sim.done_cycle - sim.doorbell_cycle
                  << " core=" << sim.dut.core_cycles
                  << " boot_to_complete=" << sim.complete_cycle - sim.boot_base << "\n";
        std::cout << "E203_COMPARE_LN1 y=" << ln1_y_mismatch << " entry_data=" << ln1_data_mismatch
                  << " entry_scale=" << ln1_scale_mismatch << "\n";
        std::cout << "E203_COMPARE_LN2 y=" << y_mismatch << " entry_data=" << data_mismatch
                  << " entry_scale=" << scale_mismatch << "\n";
        std::cout << (pass ? "E203_RTL_ENCODER_2X2_PASS\n" : "E203_RTL_ENCODER_2X2_FAIL\n");
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "E203_ENCODER_ERROR: " << error.what() << "\n";
        return 1;
    }
}
