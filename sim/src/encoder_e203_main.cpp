// End-to-end real-E203 Encoder simulation.  Before CPU reset release this
// harness only loads ITCM and shared SRAM.  Afterwards it is observation-only:
// every engine command comes from the shared-SRAM hardware task sequencer.
#include "Vencoder_e203_top.h"
#include "Vencoder_e203_top___024root.h"
#include "verilated.h"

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

class Simulation {
public:
    Vencoder_e203_top dut;
    uint64_t cycles = 0;
    uint64_t boot_base = 0, doorbell_cycle = 0, core_start_cycle = 0;
    uint64_t done_cycle = 0, complete_cycle = 0;
    bool doorbell_seen = false, core_start_seen = false, done_seen = false;
    uint64_t descriptor_reads = 0;
    std::array<bool, 800> y_seen{}, ln1_y_seen{};
    std::array<bool, 50> entry_seen{}, ln1_entry_seen{};
    std::vector<uint16_t> y = std::vector<uint16_t>(100 * 64, 0);
    std::vector<uint16_t> ln1_y = std::vector<uint16_t>(100 * 64, 0);
    struct OperandCapture {
        std::array<std::array<uint32_t, 32>, 64> data{};
        std::array<uint32_t, 64> scale{};
        std::array<bool, 64> seen{};
        uint64_t count = 0;
    };
    std::array<std::array<uint32_t, 32>, 50> entry_data{}, ln1_entry_data{}, a_entry_data{};
    std::array<uint32_t, 50> entry_scale{}, ln1_entry_scale{}, a_entry_scale{};
    std::array<bool, 50> a_entry_seen{};
    std::array<OperandCapture, 3> qkv_entries{};
    std::array<uint8_t, 32768> v_fp32{};
    std::array<uint8_t, 16384> pv_lo_fp32{};
    std::array<uint8_t, 8960> pv_hi_fp32{};
    std::array<std::array<uint8_t, 132>, 100> p_entries{};
    std::array<bool, 100> p_entry_seen{};
    uint64_t y_count = 0, entry_count = 0, ln1_y_count = 0, ln1_entry_count = 0, a_entry_count = 0;

    Simulation() {
        dut.clk = 0;
        dut.rst_n = 0;
        dut.cpu_rst_n = 0;
        dut.tb_init_valid = 0;
        dut.tb_init_addr = 0;
        dut.tb_init_strb = 0;
        for (unsigned lane = 0; lane < 8; ++lane) dut.tb_init_data[lane] = 0;
        for (int i = 0; i < 2; ++i) tick(false);
        // Propagate a complete reset pulse through E203's synchronizer before
        // firmware load.  This creates the internal falling edge required by
        // set-to-one flops (including the NICE ITAG FIFO) even with clock gating.
        dut.cpu_rst_n = 1;
        for (int i = 0; i < 4; ++i) tick(false);
        dut.cpu_rst_n = 0;
        dut.eval();
        for (int i = 0; i < 2; ++i) tick(false);
        dut.rst_n = 1;
        for (int i = 0; i < 2; ++i) tick(false);
    }

    void observe() {
        if (dut.seq_error && !done_seen) {
            std::ostringstream message;
            const auto* r = dut.rootp;
            message << "sequencer error code=" << static_cast<unsigned>(dut.seq_error_code)
                    << " stage=" << static_cast<unsigned>(dut.seq_stage)
                    << " pc=0x" << std::hex << dut.inspect_pc << std::dec
                    << " desc_reads=" << descriptor_reads
                    << " weight_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__weight_error_valid)
                    << " act_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__activation_error_valid)
                    << " quant_adapter_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__quant_adapter_error)
                    << " pack_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__pack_error_valid)
                    << " n6_wb_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__n6_wb_protocol_error)
                    << " ffn_err=" << static_cast<unsigned>(r->encoder_e203_top__DOT__ffn1_error_valid)
                    << " cycle=" << cycles << " ffn_outputs=" << r->encoder_e203_top__DOT__ffn1_dbg_output_count
                    << " ffn_drops=" << dut.ffn1_dbg_tile_drops
                    << " chain_numeric=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_ffn1_gelu__DOT__chain_numeric_error)
                    << " expected=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_ffn1_gelu__DOT__expected_entries)
                    << " local_group=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_ffn1_gelu__DOT__acc_local_group)
                    << " group_index=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_ffn1_gelu__DOT__acc_group_index);
            throw std::runtime_error(message.str());
        }
        if (dut.doorbell_pulse) {
            if (doorbell_seen) throw std::runtime_error("duplicate E203 doorbell");
            doorbell_seen = true;
            doorbell_cycle = cycles;
            std::cout << "E203_DOORBELL cycle=" << cycles << " pc=0x" << std::hex
                      << dut.inspect_pc << std::dec << "\n";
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
            const unsigned entry = dut.dbg_p_fill_entry;
            if (entry >= 100 || p_entry_seen[entry])
                throw std::runtime_error("Softmax Entry duplicate/out-of-range tag");
            p_entry_seen[entry] = true;
            for (unsigned byte = 0; byte < 128; ++byte)
                p_entries[entry][byte] = (dut.dbg_softmax_fill_data[byte / 4] >>
                                          ((byte % 4) * 8)) & 0xFFu;
            for (unsigned lane = 0; lane < 4; ++lane)
                p_entries[entry][128 + lane] = (dut.dbg_softmax_fill_scale >> (lane * 8)) & 0xFFu;
        }
        if (dut.seq_stage == 3) {
            if (dut.dbg_sram_wr_valid && dut.dbg_sram_wr_ready) {
                const uint32_t addr = dut.dbg_sram_wr_addr;
                const uint32_t strb = dut.dbg_sram_wr_strb;
                for (unsigned byte = 0; byte < 32; ++byte) {
                    const uint32_t offset = addr - 0x30000u + byte;
                    if (((strb >> byte) & 1u) && offset < v_fp32.size())
                        v_fp32[offset] = (dut.dbg_sram_wr_data[byte / 4] >>
                                          ((byte % 4) * 8)) & 0xFFu;
                }
            }
        }
        if ((dut.seq_stage == 5 || dut.seq_stage == 6) &&
            dut.dbg_sram_wr_valid && dut.dbg_sram_wr_ready) {
            const bool lo = dut.seq_stage == 5;
            const uint32_t base = lo ? 0x46000u : 0x4a000u;
            uint8_t* bytes = lo ? pv_lo_fp32.data() : pv_hi_fp32.data();
            const size_t size = lo ? pv_lo_fp32.size() : pv_hi_fp32.size();
            const uint32_t strb = dut.dbg_sram_wr_strb;
            for (unsigned byte = 0; byte < 32; ++byte) {
                const uint32_t offset = dut.dbg_sram_wr_addr - base + byte;
                if (((strb >> byte) & 1u) && offset < size)
                    bytes[offset] = (dut.dbg_sram_wr_data[byte / 4] >> ((byte % 4) * 8)) & 0xFFu;
            }
        }
        if (dut.seq_stage >= 2 && dut.seq_stage <= 4) {
            const auto* r = dut.rootp;
            if (r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_valid) {
                auto& capture = qkv_entries[dut.seq_stage - 2];
                const unsigned entry = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_entry;
                if (entry >= 64 || capture.seen[entry])
                    throw std::runtime_error("QKV Entry duplicate/out-of-range tag");
                capture.seen[entry] = true;
                for (unsigned word = 0; word < 32; ++word)
                    capture.data[entry][word] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_data[word];
                capture.scale[entry] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_scale;
                ++capture.count;
            }
        }
        if (dut.seq_stage >= 5 && dut.seq_stage <= 7) {
            const auto* r = dut.rootp;
            if (r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_valid &&
                !r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_is_weight) {
                const unsigned entry = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_entry;
                if (entry >= 50 || a_entry_seen[entry])
                    throw std::runtime_error("A Entry duplicate/out-of-range tag");
                a_entry_seen[entry] = true;
                for (unsigned word = 0; word < 32; ++word)
                    a_entry_data[entry][word] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_data[word];
                a_entry_scale[entry] = r->encoder_e203_top__DOT__u_engine__DOT__pack_fill_scale;
                ++a_entry_count;
            }
        }
        if (dut.seq_stage == 8 || dut.seq_stage >= 14) {
            const bool ln1 = dut.seq_stage == 8;
            auto& active_y_seen = ln1 ? ln1_y_seen : y_seen;
            auto& active_entry_seen = ln1 ? ln1_entry_seen : entry_seen;
            auto& active_y = ln1 ? ln1_y : y;
            auto& active_entry_data = ln1 ? ln1_entry_data : entry_data;
            auto& active_entry_scale = ln1 ? ln1_entry_scale : entry_scale;
            auto& active_y_count = ln1 ? ln1_y_count : y_count;
            auto& active_entry_count = ln1 ? ln1_entry_count : entry_count;
            if (dut.n6_dbg_y_valid) {
                const unsigned rg = dut.n6_dbg_y_row_group;
                const unsigned pair = dut.n6_dbg_y_pair_index;
                const unsigned tag = rg * 32 + pair;
                if (rg >= 25 || pair >= 32 || active_y_seen[tag])
                    throw std::runtime_error(ln1 ? "LN1 Y duplicate/out-of-range tag" :
                                                   "LN2 Y duplicate/out-of-range tag");
                active_y_seen[tag] = true;
                for (unsigned lane = 0; lane < 8; ++lane) {
                    const unsigned index = (rg * 4 + lane / 2) * 64 + pair * 2 + lane % 2;
                    active_y[index] = (dut.n6_dbg_y_data[lane / 2] >> ((lane % 2) * 16)) & 0xFFFFu;
                }
                ++active_y_count;
            }
            if (dut.n6_dbg_fill_valid) {
                const unsigned entry = dut.n6_dbg_fill_entry;
                if (entry >= 50 || active_entry_seen[entry])
                    throw std::runtime_error(ln1 ? "LN1 Entry duplicate/out-of-range tag" :
                                                   "LN2 Entry duplicate/out-of-range tag");
                active_entry_seen[entry] = true;
                for (unsigned word = 0; word < 32; ++word)
                    active_entry_data[entry][word] = dut.n6_dbg_fill_data[word];
                active_entry_scale[entry] = dut.n6_dbg_fill_scale;
                ++active_entry_count;
            }
        }
    }

    bool tick(bool monitor = true) {
        dut.clk = 0;
        dut.eval();
        Verilated::timeInc(1);
        const bool init_accepted = dut.tb_init_valid && dut.tb_init_ready;
        if (monitor) {
            if (dut.dbg_desc_rd_valid && dut.dbg_desc_rd_ready) {
                const uint32_t addr = dut.dbg_desc_rd_addr;
                if (addr < 0x7F800u || addr >= 0x80000u || (addr & 31u)) {
                    std::ostringstream message;
                    message << "descriptor read outside shared-SRAM window addr=0x"
                            << std::hex << addr << " stage=" << static_cast<unsigned>(dut.seq_stage)
                            << " doorbell=" << doorbell_seen;
                    throw std::runtime_error(message.str());
                }
                ++descriptor_reads;
            }
            observe();
        }
        dut.clk = 1;
        dut.eval();
        Verilated::timeInc(1);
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

    void releaseCpu() {
        if (dut.tb_init_valid) throw std::runtime_error("preload still active at CPU release");
        boot_base = cycles;
        dut.cpu_rst_n = 1;
    }

    void traceBoot(uint64_t boot_cycles) const {
        const auto* r = dut.rootp;
        const auto& itcm = r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_itcm_ram__DOT__u_e203_itcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__mem_r;
        if (boot_cycles == 0) {
            std::cout << "E203_ITCM[0]=0x" << std::hex << std::setw(16) << std::setfill('0')
                      << itcm[0] << " [1]=0x" << std::setw(16) << itcm[1] << std::dec << "\n";
        }
        std::cout << "E203_BOOT " << boot_cycles
                  << " rst_sync=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_reset_ctrl__DOT__rst_sync_r)
                  << " pc=0x" << std::hex << dut.inspect_pc
                  << " ifu_pc=0x" << r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__ifu_pc_dfflr__DOT__qout_r
                  << " fetch_pc=0x" << r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__pc_dfflr__DOT__qout_r
                  << " cmd_addr=0x" << r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__ifu2biu_icb_cmd_addr
                  << " ir=0x" << r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__ifu_o_ir
                  << std::dec
                  << " cmd_r=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ift2icb__DOT__ifu_icb_cmd_ready)
                  << " rsp_v=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ift2icb__DOT__ifu_icb_rsp_valid)
                  << " ir_v=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__ir_valid_dfflr__DOT__qout_r)
                  << " rst_flag=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__reset_flag_dffrs__DOT__qout_r)
                  << " rst_req=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__reset_req_dfflr__DOT__qout_r)
                  << " rst_set=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__reset_req_set)
                  << " rst_clr=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__reset_req_clr)
                  << " out_flag=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_ifu__DOT__u_e203_ifu_ifetch__DOT__out_flag_dfflr__DOT__qout_r)
                  << " ram_addr=" << r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_itcm_ram__DOT__u_e203_itcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__addr_r
                  << " illegal=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__dec_ilegl)
                  << " nice_req=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__nice_req_valid)
                  << " nice_state=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_nice_core__DOT__state)
                  << " oitf_empty=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__oitf_empty)
                  << " itag_vec=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_r)
                  << " itag_wen=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__wen)
                  << " itag_vec_en=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_en)
                  << " itag_vec_nxt=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_nxt)
                  << " itag_vec0=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_0_dfflrs__DOT__qout_r)
                  << " itag_vec31=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_31_dfflr__DOT__qout_r)
                  << " itag_wptr0=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__wptr_vec_0_dfflrs__DOT__qout_r)
                  << " itag_rptr0=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__rptr_vec_0_dfflrs__DOT__qout_r)
                  << " wbck_sel_nice=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_longpwbck__DOT__wbck_sel_nice)
                  << "\n";
    }

    void dumpOutputs(const std::string& directory) const {
        auto dumpN6 = [&](const std::string& prefix, const std::vector<uint16_t>& values,
                          const std::array<std::array<uint32_t, 32>, 50>& data,
                          const std::array<uint32_t, 50>& scales) {
            std::ofstream y_out(directory + "/" + prefix + "_y_q88.hex");
            for (uint16_t value : values) y_out << hex16(value) << '\n';
            std::ofstream data_out(directory + "/" + prefix + "_entry_data.hex");
            std::ofstream scale_out(directory + "/" + prefix + "_entry_scale.hex");
            for (unsigned entry = 0; entry < 50; ++entry) {
                data_out << std::hex << std::setw(8) << std::setfill('0');
                for (int word = 31; word >= 0; --word)
                    data_out << std::setw(8) << data[entry][word];
                data_out << '\n';
                scale_out << std::hex << std::setw(8) << std::setfill('0') << scales[entry] << '\n';
            }
            if (!y_out || !data_out || !scale_out)
                throw std::runtime_error("failed to dump E203 " + prefix + " outputs");
        };
        dumpN6("ln1", ln1_y, ln1_entry_data, ln1_entry_scale);
        dumpN6("ln2", y, entry_data, entry_scale);
        std::ofstream a_data(directory + "/a_entry_data.hex");
        std::ofstream a_scale(directory + "/a_entry_scale.hex");
        for (unsigned entry = 0; entry < 50; ++entry) {
            a_data << std::hex << std::setw(8) << std::setfill('0');
            for (int word = 31; word >= 0; --word)
                a_data << std::setw(8) << a_entry_data[entry][word];
            a_data << '\n';
            a_scale << std::hex << std::setw(8) << std::setfill('0') << a_entry_scale[entry] << '\n';
        }
        if (!a_data || !a_scale) throw std::runtime_error("failed to dump E203 A outputs");
        std::ofstream v_out(directory + "/v_fp32.bin", std::ios::binary);
        v_out.write(reinterpret_cast<const char*>(v_fp32.data()), v_fp32.size());
        std::ofstream pv_lo_out(directory + "/pv_lo_fp32.bin", std::ios::binary);
        std::ofstream pv_hi_out(directory + "/pv_hi_fp32.bin", std::ios::binary);
        pv_lo_out.write(reinterpret_cast<const char*>(pv_lo_fp32.data()), pv_lo_fp32.size());
        pv_hi_out.write(reinterpret_cast<const char*>(pv_hi_fp32.data()), pv_hi_fp32.size());
        std::ofstream p_out(directory + "/p_entries.bin", std::ios::binary);
        for (const auto& entry : p_entries)
            p_out.write(reinterpret_cast<const char*>(entry.data()), entry.size());
        const std::array<std::string, 3> names{"q", "k", "v"};
        for (unsigned operand = 0; operand < 3; ++operand) {
            std::ofstream data_out(directory + "/" + names[operand] + "_entry_data.hex");
            std::ofstream scale_out(directory + "/" + names[operand] + "_entry_scale.hex");
            for (unsigned entry = 0; entry < 64; ++entry) {
                data_out << std::hex << std::setw(8) << std::setfill('0');
                for (int word = 31; word >= 0; --word)
                    data_out << std::setw(8) << qkv_entries[operand].data[entry][word];
                data_out << '\n';
                scale_out << std::hex << std::setw(8) << std::setfill('0')
                          << qkv_entries[operand].scale[entry] << '\n';
            }
        }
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

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string image_dir = argc > 1 ? argv[1] : "results/e203_image";
    const std::string baseline_dir = argc > 2 ? argv[2] : "results/encoder_full";
    const std::string output_dir = argc > 3 ? argv[3] : "results/e203_run";
    const char* timeout_env = std::getenv("E203_MAX_CYCLES");
    const uint64_t max_cycles = timeout_env ? std::strtoull(timeout_env, nullptr, 0) : 200000;
    try {
        const auto preload = loadPreload(image_dir + "/e203_sram_preload.hex");
        const auto firmware = loadWords("firmware/e203_firmware.hex");
        Simulation sim;
        sim.loadFirmware(firmware);
        for (const auto& record : preload) sim.initWrite(record);
        std::cout << "E203_PRELOAD_PASS records=" << preload.size()
                  << " firmware_words=" << firmware.size() << " cycles=" << sim.cycles << "\n";
        sim.releaseCpu();
        const char* boot_trace_env = std::getenv("E203_BOOT_TRACE");
        const uint64_t boot_trace_cycles = boot_trace_env ? std::strtoull(boot_trace_env, nullptr, 0) : 0;
        if (boot_trace_cycles) sim.traceBoot(0);
        uint64_t boot_cycles = 0;
        unsigned previous_stage = 0;
        std::array<unsigned, 2> mxe_read_traces{};
        bool buffer_dumped = false;
        while (!sim.dut.complete_accepted && boot_cycles < max_cycles) {
            if (boot_cycles < boot_trace_cycles) sim.traceBoot(boot_cycles);
            const auto* r = sim.dut.rootp;
            if ((sim.dut.seq_stage == 5 || sim.dut.seq_stage == 6) &&
                r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__valid_d1) {
                const unsigned slot = sim.dut.seq_stage - 5;
                if (mxe_read_traces[slot] < 8) {
                    const auto& act = r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_activation_reuse_buffer__DOT__selected_dout;
                    const auto& weight = r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_weight_cache__DOT__selected_dout;
                    std::cout << "MXE_READ stage=" << static_cast<unsigned>(sim.dut.seq_stage)
                              << " index=" << mxe_read_traces[slot]
                              << " offset=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__cache_rd_offset)
                              << " act_bank=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_activation_reuse_buffer__DOT__rd_bank_d1)
                              << " act_addr=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_activation_reuse_buffer__DOT__bank0_addr)
                              << " wt_bank=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_weight_cache__DOT__rd_bank_d1)
                              << " wt_addr=" << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_weight_cache__DOT__bank0_addr)
                              << " act=" << std::hex << act[0] << ":" << act[32]
                              << " wt=" << weight[0] << ":" << weight[32] << std::dec << "\n";
                    ++mxe_read_traces[slot];
                }
            }
            sim.tick();
            ++boot_cycles;
            if (sim.dut.seq_stage != previous_stage) {
                previous_stage = sim.dut.seq_stage;
                std::cout << "E203_STAGE " << previous_stage << " cycle=" << sim.cycles
                          << " pc=0x" << std::hex << sim.dut.inspect_pc << std::dec << "\n";
            }
            if (sim.dut.seq_stage == 5 && !buffer_dumped) {
                buffer_dumped = true;
                auto loadBytes = [](const std::string& path) {
                    std::ifstream input(path, std::ios::binary);
                    if (!input) throw std::runtime_error("cannot open Buffer reference: " + path);
                    return std::vector<uint8_t>(std::istreambuf_iterator<char>(input),
                                                std::istreambuf_iterator<char>());
                };
                const auto reference = loadBytes(baseline_dir + "/pv_buffer.bin");
                if (reference.size() != 164 * 132)
                    throw std::runtime_error("invalid direct PV Buffer reference size");
                const auto& p_mem = r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_activation_reuse_buffer__DOT__g_lane_group__BRA__0__KET____DOT__u_bank0__DOT__mem;
                const auto& v_mem = r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__u_weight_cache__DOT__g_lane_group__BRA__0__KET____DOT__u_bank0__DOT__mem;
                std::ofstream raw(output_dir + "/pv_buffer.bin", std::ios::binary);
                uint64_t p_mismatches = 0, v_mismatches = 0;
                for (unsigned entry = 0; entry < 164; ++entry) {
                    const auto& mem = entry < 100 ? p_mem : v_mem;
                    const unsigned mem_entry = entry < 100 ? entry : entry - 100;
                    for (unsigned lane = 0; lane < 4; ++lane) {
                        for (unsigned byte = 0; byte < 33; ++byte) {
                            const uint8_t actual = (mem[mem_entry][lane * 8 + byte / 4] >> ((byte % 4) * 8)) & 0xFFu;
                            raw.write(reinterpret_cast<const char*>(&actual), 1);
                            const uint8_t expected = reference[entry * 132 + lane * 33 + byte];
                            if (actual != expected) {
                                uint64_t& mismatches = entry < 100 ? p_mismatches : v_mismatches;
                                if (mismatches < 4)
                                    std::cout << (entry < 100 ? "P" : "V") << "_BUFFER_MISMATCH entry=" << mem_entry
                                              << " lane=" << lane << " byte=" << byte
                                              << " actual=" << std::hex << unsigned(actual)
                                              << " expected=" << unsigned(expected) << std::dec << "\n";
                                ++mismatches;
                            }
                        }
                    }
                }
                std::cout << "BUFFER_COMPARE p=" << p_mismatches << " v=" << v_mismatches << "\n";
            }
        }
        if (!sim.dut.complete_accepted) {
            std::ostringstream message;
            message << "E203 timeout boot_cycles=" << boot_cycles
                    << " stage=" << static_cast<unsigned>(sim.dut.seq_stage)
                    << " busy=" << static_cast<unsigned>(sim.dut.seq_busy)
                    << " done=" << static_cast<unsigned>(sim.dut.seq_done)
                    << " pc=0x" << std::hex << sim.dut.inspect_pc << std::dec
                    << " gemm_issue=" << sim.dut.dbg_gemm_issue
                    << " gemm_received=" << sim.dut.dbg_gemm_received
                    << " writer=" << sim.dut.dbg_writer_completed
                    << " quant=" << sim.dut.dbg_quant_completed
                    << " y=" << sim.y_count << " entries=" << sim.entry_count
                    << " n6_busy=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__n6_busy)
                    << " n6_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__n6_done_flag)
                    << " gemm_done_flag=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__gemm_done_flag)
                    << " y_start=" << sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__n6_y_start_count
                    << " entry_start=" << sim.dut.rootp->encoder_e203_top__DOT__u_task_sequencer__DOT__n6_entry_write_start_count
                    << " y_writes=" << sim.dut.n6_wb_y_writes
                    << " entry_writes=" << sim.dut.n6_wb_entry_writes
                    << " nice_state=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_nice_core__DOT__state)
                    << " nice_result=0x" << std::hex << sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_nice_core__DOT__result
                    << " x2=0x" << sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_regfile__DOT__rf_r[2]
                    << " csr_rsp=0x" << sim.dut.rootp->encoder_e203_top__DOT__seq_csr_rsp_rdata << std::dec
                    << " itag_vec=0x" << std::hex << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__vec_r)
                    << " itag_rptr=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__dp_gt1__DOT__rptr_vec_31_dfflr__DOT__qout_r)
                    << " itag_wptr=" << static_cast<unsigned>(sim.dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_cpu__DOT__u_e203_core__DOT__u_e203_exu__DOT__u_e203_exu_alu__DOT__u_e203_exu_nice__DOT__u_nice_itag_fifo__DOT__dp_gt0__DOT__dp_gt1__DOT__wptr_vec_31_dfflr__DOT__qout_r) << std::dec;
            throw std::runtime_error(message.str());
        }
        sim.complete_cycle = sim.cycles;
        const uint32_t completion_status = sim.dut.complete_write_data;
        const bool status_ok = (completion_status & 2u) && !(completion_status & 4u);
        bool counts_ok = sim.doorbell_seen && sim.core_start_seen && sim.done_seen &&
            sim.descriptor_reads == 64 && sim.y_count == 800 && sim.entry_count == 50 &&
            sim.ln1_y_count == 800 && sim.ln1_entry_count == 50 && sim.a_entry_count == 50 &&
            sim.dut.n6_wb_y_writes == 800 && sim.dut.n6_wb_entry_writes == 50 &&
            sim.dut.n6_dbg_tile_drops == 0 && sim.dut.ffn1_dbg_tile_drops == 0;
        for (bool seen : sim.y_seen) counts_ok = counts_ok && seen;
        for (bool seen : sim.entry_seen) counts_ok = counts_ok && seen;
        for (bool seen : sim.ln1_y_seen) counts_ok = counts_ok && seen;
        for (bool seen : sim.ln1_entry_seen) counts_ok = counts_ok && seen;
        if (!counts_ok) {
            std::ostringstream message;
            message << "E203 output count/protocol acceptance failed"
                    << " ln1_y=" << sim.ln1_y_count << " ln1_entries=" << sim.ln1_entry_count
                    << " a_entries=" << sim.a_entry_count << " ln2_y=" << sim.y_count
                    << " ln2_entries=" << sim.entry_count << " descriptors=" << sim.descriptor_reads;
            throw std::runtime_error(message.str());
        }
        sim.dumpOutputs(output_dir);

        const uint64_t ln1_y_mismatch = compareLines(loadLines(output_dir + "/ln1_y_q88.hex"),
            loadLines(baseline_dir + "/ln1_y_q88.hex"), 6336, "ln1_y_q88");
        const uint64_t ln1_data_mismatch = compareLines(loadLines(output_dir + "/ln1_entry_data.hex"),
            loadLines(baseline_dir + "/ln1_entry_data.hex"), 50, "ln1_entry_data");
        const uint64_t ln1_scale_mismatch = compareLines(loadLines(output_dir + "/ln1_entry_scale.hex"),
            loadLines(baseline_dir + "/ln1_entry_scale.hex"), 50, "ln1_entry_scale");
        const auto actual_y = loadLines(output_dir + "/ln2_y_q88.hex");
        const auto actual_data = loadLines(output_dir + "/ln2_entry_data.hex");
        const auto actual_scale = loadLines(output_dir + "/ln2_entry_scale.hex");
        const uint64_t y_mismatch = compareLines(actual_y,
            loadLines(baseline_dir + "/ln2_y_q88.hex"), 6336, "ln2_y_q88");
        const uint64_t data_mismatch = compareLines(actual_data,
            loadLines(baseline_dir + "/ln2_entry_data.hex"), 50, "ln2_entry_data");
        const uint64_t scale_mismatch = compareLines(actual_scale,
            loadLines(baseline_dir + "/ln2_entry_scale.hex"), 50, "ln2_entry_scale");
        const uint64_t mismatches = ln1_y_mismatch + ln1_data_mismatch + ln1_scale_mismatch +
                                    y_mismatch + data_mismatch + scale_mismatch;
        const bool pass = status_ok && counts_ok && mismatches == 0;

        std::ofstream json(output_dir + "/summary.json");
        json << std::setprecision(12) << "{\n"
             << "  \"status\":\"" << (pass ? "E203_RTL_ENCODER_PASS" : "FAIL") << "\",\n"
             << "  \"control_path\":\"real E203 ITCM firmware -> custom-3 NICE -> mem ICB -> shared-SRAM task sequencer\",\n"
             << "  \"firmware_words\":" << firmware.size() << ",\"preload_records\":" << preload.size() << ",\n"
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
                    static_cast<double>(sim.complete_cycle - sim.boot_base) / 150.0 << ",\n"
             << "  \"ln1_y_values_compared\":6336,\"ln1_entries_compared\":50,\n"
             << "  \"ln1_y_mismatches\":" << ln1_y_mismatch
             << ",\"ln1_entry_data_mismatches\":" << ln1_data_mismatch
             << ",\"ln1_entry_scale_mismatches\":" << ln1_scale_mismatch << ",\n"
             << "  \"ln2_y_values_compared\":6336,\"ln2_entries_compared\":50,\n"
             << "  \"ln2_y_mismatches\":" << y_mismatch
             << ",\"ln2_entry_data_mismatches\":" << data_mismatch
             << ",\"ln2_entry_scale_mismatches\":" << scale_mismatch << ",\n"
             << "  \"completion_status\":" << completion_status << "\n}\n";
        std::cout << "E203_CYCLES doorbell_to_done=" << sim.done_cycle - sim.doorbell_cycle
                  << " core=" << sim.dut.core_cycles
                  << " boot_to_complete=" << sim.complete_cycle - sim.boot_base << "\n";
        std::cout << "E203_COMPARE_LN1 y=" << ln1_y_mismatch << " entry_data=" << ln1_data_mismatch
                  << " entry_scale=" << ln1_scale_mismatch << "\n";
        std::cout << "E203_COMPARE_LN2 y=" << y_mismatch << " entry_data=" << data_mismatch
                  << " entry_scale=" << scale_mismatch << "\n";
        std::cout << (pass ? "E203_RTL_ENCODER_PASS\n" : "E203_RTL_ENCODER_FAIL\n");
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "E203_ENCODER_ERROR: " << error.what() << "\n";
        return 1;
    }
}
