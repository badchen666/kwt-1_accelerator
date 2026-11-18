// End-to-end real-E203 2x2 Encoder simulation. Before CPU reset release this
// harness only loads ITCM and shared SRAM. Afterwards it is observation-only:
// every engine command comes from the shared-SRAM hardware task sequencer.
#include "Vencoder_e203_top.h"
#if VM_TRACE_SAIF
#include "verilated_saif_c.h"
#endif
#if VM_TRACE_VCD
#include "verilated_vcd_c.h"
#endif
#include "Vencoder_e203_top___024root.h"
#include "verilated.h"

#include <array>
#include <algorithm>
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
#if VM_TRACE_SAIF
    VerilatedSaifC power_trace;
#endif
#if VM_TRACE_VCD
    VerilatedVcdC vcd_trace;
#endif
    bool power_tracing=false;
    bool vcd_tracing=false;
    void dumpTraces(uint64_t timestamp) {
#if VM_TRACE_SAIF
        if(power_tracing)power_trace.dump(timestamp);
#endif
#if VM_TRACE_VCD
        if(vcd_tracing)vcd_trace.dump(timestamp);
#endif
    }
    void startPower() {
#if VM_TRACE_SAIF
        if(const char* path=std::getenv("POWER_SAIF")) {
            power_trace.open(path);power_tracing=true;
        }
#endif
#if VM_TRACE_VCD
        if(const char* path=std::getenv("SIM_VCD")) {
            vcd_trace.open(path);vcd_tracing=true;
        }
#endif
    }
    void stopPower() {
        if(power_tracing || vcd_tracing) {
            dut.clk=0;dut.eval();
            dumpTraces(uint64_t((cycles-boot_base)*6667ULL));
        }
#if VM_TRACE_SAIF
        if(power_tracing) {
            power_trace.close();power_tracing=false;
        }
#endif
#if VM_TRACE_VCD
        if(vcd_tracing) {
            vcd_trace.close();vcd_tracing=false;
        }
#endif
    }
    uint64_t cycles = 0;
    uint64_t boot_base = 0, doorbell_cycle = 0, core_start_cycle = 0;
    uint64_t done_cycle = 0, complete_cycle = 0, copy_done_cycle = 0;
    bool doorbell_seen = false, core_start_seen = false, done_seen = false;
    uint64_t descriptor_reads = 0;
    std::ofstream sysbus_trace;
    void openSysbusTrace(const std::string& directory) {
        const char* enabled = std::getenv("SYSBUS_TRACE");
        if (!enabled || !*enabled) return;
        sysbus_trace.open(directory + "/sysbus32_cycle.csv");
        if (!sysbus_trace) throw std::runtime_error("cannot create SysBus cycle trace");
        sysbus_trace << "cycle,stage,owner,read,address,accepted,response,sram_read,sram_write,"
                        "mxe,softmax,ln,gelu,weight,activation,quant,writeback,"
                        "ab_read_bank,ab_write_bank,wb_read_bank,wb_write_bank,wmask,wdata\n";
    }
    void captureSysbus() {
        if (!sysbus_trace) return;
        const auto* r = dut.rootp;
        const bool dma_valid = r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_sram_adapter__DOT__sysbus_cmd_valid;
        const bool host_valid = r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__host_sysbus_cmd_valid;
        const bool ready = r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__selected_ready;
        const bool accepted = (dma_valid || host_valid) && ready;
        const bool owner = !dma_valid && host_valid;
        const bool softmax = r->encoder_e203_top__DOT__u_engine__DOT__u_softmax__DOT__u_s2__DOT__busy;
        const int ab_read_bank = r->encoder_e203_top__DOT__mxe_valid_in ?
            r->encoder_e203_top__DOT__activation_reuse_buffer_bank : -1;
        const int ab_write_bank = r->encoder_e203_top__DOT__trace_ab_wr_valid ?
            r->encoder_e203_top__DOT__trace_ab_wr_bank : -1;
        const int wb_read_bank = r->encoder_e203_top__DOT__mxe_valid_in ?
            r->encoder_e203_top__DOT__weight_reuse_buffer_bank : -1;
        const int wb_write_bank = r->encoder_e203_top__DOT__trace_wb_wr_valid ?
            r->encoder_e203_top__DOT__trace_wb_wr_bank : -1;
        sysbus_trace << (cycles-boot_base) << ',' << static_cast<unsigned>(dut.seq_stage) << ','
                     << owner << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__selected_read) << ','
                     << r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__selected_addr << ','
                     << accepted << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__rsp_valid) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__sram_r0_en) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__sram_w0_en) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_mxe__DOT__valid_d1) << ','
                     << softmax << ',' << static_cast<unsigned>(r->encoder_e203_top__DOT__n6_busy) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__ffn1_busy) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__weight_busy) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__activation_busy) << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__pack_busy) << ','
                     << (dut.dbg_writer_occupancy != 0) << ','
                     << ab_read_bank << ',' << ab_write_bank << ','
                     << wb_read_bank << ',' << wb_write_bank << ','
                     << static_cast<unsigned>(r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__selected_wmask) << ','
                     << r->encoder_e203_top__DOT__u_engine__DOT__u_r2__DOT__u_shared_sram_sysbus__DOT__selected_wdata << '\n';
    }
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

    Simulation() {
#if VM_TRACE_SAIF
        dut.trace(&power_trace,99);
#endif
#if VM_TRACE_VCD
        const char* vcd_depth = std::getenv("SIM_VCD_DEPTH");
        dut.trace(&vcd_trace,vcd_depth ? std::max(1,std::atoi(vcd_depth)) : 1);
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
        dumpTraces(uint64_t((cycles-boot_base)*6667ULL+(dut.clk?3333ULL:0ULL)));
        Verilated::timeInc(1);

        profileTick();
        captureSysbus();
        last_host_cmd=dut.host_dtcm_cmd_valid && dut.host_dtcm_cmd_ready;
        last_host_rsp=dut.host_dtcm_rsp_valid && dut.host_dtcm_rsp_ready;
        if(last_host_cmd)++host_dtcm_writes;
        if(dut.tb_init_valid)throw std::runtime_error("shared-SRAM direct preload forbidden");
        if(dut.dbg_cpu_copy_fire) {
            if(cpu_copy_writes>=expected_copy.size())throw std::runtime_error("extra CPU data write");
            auto e=expected_copy[cpu_copy_writes];uint32_t bitmask=0;
            for(unsigned b=0;b<4;b++)if((e.mask>>b)&1)bitmask|=255u<<(8*b);
            if(dut.dbg_cpu_copy_addr!=e.addr || dut.dbg_cpu_copy_mask!=e.mask || ((dut.dbg_cpu_copy_data^e.data)&bitmask))
                throw std::runtime_error("CPU copy address/data/mask mismatch");
            ++cpu_copy_writes;cpu_copy_bytes+=__builtin_popcount(e.mask);
        }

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
        dumpTraces(uint64_t((cycles-boot_base)*6667ULL+(dut.clk?3333ULL:0ULL)));
        Verilated::timeInc(1);
        ++cycles;
        return init_accepted;
    }


    struct ExpectedWrite {uint32_t addr,data,mask;};
    std::vector<ExpectedWrite> expected_copy;
    uint64_t cpu_copy_writes=0,cpu_copy_bytes=0,host_dtcm_writes=0;
    bool last_host_cmd=false,last_host_rsp=false;
    void setCopyExpected(const std::vector<InitRecord>& records) {
        expected_copy.clear();
        for (const auto& rec:records) {
            if(rec.strb!=0xffffffffu && rec.strb!=1)throw std::runtime_error("unsupported export mask");
            for(unsigned j=0;j<8;j++) {
                uint32_t mask=(rec.strb>>(4*j))&15;
                if(mask)expected_copy.push_back({rec.addr+4*j,rec.words[j],mask});
            }
        }
    }
    uint32_t mailbox()const {
        return dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_dtcm_ram__DOT__u_e203_dtcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__mem_r[0xfff0/4];
    }
    void hostWrite(uint32_t addr,uint32_t value) {
        host_busy=true;
        dut.host_dtcm_cmd_valid=1;dut.host_dtcm_cmd_addr=addr;dut.host_dtcm_cmd_wdata=value;dut.host_dtcm_rsp_ready=1;
        bool sent=false;
        for(unsigned guard=0;guard<2000;guard++) {
            tick();
            if(last_host_cmd){sent=true;dut.host_dtcm_cmd_valid=0;}
            if(last_host_rsp){if(!sent)throw std::runtime_error("host response before request");host_busy=false;return;}
        }
        std::ostringstream reason;
        reason << "host DTCM write timeout addr=" << std::hex << addr << " pc=" << dut.inspect_pc
               << std::dec << " sent=" << sent << " ready=" << unsigned(dut.host_dtcm_cmd_ready)
               << " rsp=" << unsigned(dut.host_dtcm_rsp_valid) << " accepted=" << host_dtcm_writes
               << " cycles=" << cycles;
        throw std::runtime_error(reason.str());
    }
    void waitEmpty() {
        uint64_t start=cycles;
        while(mailbox()!=0){tick();if(cycles-start>1000000)throw std::runtime_error("CPU copy chunk timeout");}
    }
    void feedDtcmSerial(const std::vector<InitRecord>& records) {
        if(mailbox()!=0)throw std::runtime_error("initial mailbox is not empty");
        for(size_t begin=0;begin<records.size();begin+=512) {
            waitEmpty();size_t end=std::min(records.size(),begin+512);
            uint32_t addr=0x90000000;
            for(size_t i=begin;i<end;i++) {
                hostWrite(addr,records[i].addr);addr+=4;
                hostWrite(addr,records[i].strb);addr+=4;
                for(auto value:records[i].words){hostWrite(addr,value);addr+=4;}
            }
            hostWrite(0x9000fff0,static_cast<uint32_t>(end-begin));
            waitEmpty();
        }
        if(cpu_copy_writes!=expected_copy.size())throw std::runtime_error("incomplete CPU data writes");
        hostWrite(0x9000fff0,0xffffffff);
    }


    bool host_busy=false;
    uint64_t host_service_cycles=0,cpu_copy_pc_cycles=0,cpu_input_wait_pc_cycles=0,host_copy_overlap_cycles=0;
    uint64_t source_words=0,packed_records=0,paired_records=0;
    uint32_t wait_begin=0x80000014,record_begin=0x80000024,copy_end=0x80000098;
    struct Span {uint64_t start,end;unsigned mask;};
    std::vector<Span> spans;
    void configureProfile() {
        if(auto p=std::getenv("COPY_WAIT_PC"))wait_begin=std::strtoul(p,nullptr,0);
        if(auto p=std::getenv("COPY_RECORD_PC"))record_begin=std::strtoul(p,nullptr,0);
        if(auto p=std::getenv("COPY_END_PC"))copy_end=std::strtoul(p,nullptr,0);
    }
    void profileTick() {
        const auto pc=dut.inspect_pc;
        bool copying=!doorbell_seen && pc>=record_begin && pc<copy_end;
        bool waiting=!doorbell_seen && pc>=wait_begin && pc<record_begin;
        if(host_busy)++host_service_cycles;
        if(copying)++cpu_copy_pc_cycles;
        if(waiting)++cpu_input_wait_pc_cycles;
        if(host_busy && copying)++host_copy_overlap_cycles;
        unsigned mask=(host_busy?1:0)|(copying?2:0)|(waiting?4:0)|((doorbell_seen && !done_seen)?8:0);
        if(!spans.empty() && spans.back().mask==mask)spans.back().end=cycles+1;
        else spans.push_back({cycles,cycles+1,mask});
    }
    uint32_t slotFlag(unsigned slot)const {
        return dut.rootp->encoder_e203_top__DOT__u_e203_cpu_top__DOT__u_e203_srams__DOT__u_e203_dtcm_ram__DOT__u_e203_dtcm_gnrl_ram__DOT__u_sirv_sim_ram__DOT__mem_r[0xfff0/4+slot];
    }
    void waitSlot(unsigned slot) {
        auto start=cycles;
        while(slotFlag(slot)){tick();if(cycles-start>1000000)throw std::runtime_error("compact slot timeout");}
    }


    uint64_t max_host_outstanding=0;
    void hostBurst(uint32_t addr,const std::vector<uint32_t>& words) {
        host_busy=true;size_t sent=0,received=0;dut.host_dtcm_rsp_ready=1;
        uint64_t start=cycles;
        while(received<words.size()) {
            bool valid=sent<words.size() && sent-received<8;
            dut.host_dtcm_cmd_valid=valid;
            if(valid){dut.host_dtcm_cmd_addr=addr+4*sent;dut.host_dtcm_cmd_wdata=words[sent];}
            tick();
            if(last_host_cmd)++sent;
            if(last_host_rsp)++received;
            if(received>sent)throw std::runtime_error("burst response without command");
            max_host_outstanding=std::max(max_host_outstanding,uint64_t(sent-received));
            if(cycles-start>1000000)throw std::runtime_error("host burst timeout");
        }
        dut.host_dtcm_cmd_valid=0;host_busy=false;
    }
    void hostSupply(uint32_t addr,const std::vector<uint32_t>& words) {
        bool pipeline=std::getenv("COPY_HOST_PIPELINE") && std::string(std::getenv("COPY_HOST_PIPELINE"))=="1";
        if(pipeline)hostBurst(addr,words);
        else for(auto value:words){hostWrite(addr,value);addr+=4;}
        source_words+=words.size();
    }

    void feedRange(const std::vector<InitRecord>& records,bool pipeline=false) {
        struct Range {uint32_t addr;bool mx;std::vector<uint32_t> data;};
        struct Chunk {std::vector<uint32_t> words;unsigned segments=0;};
        unsigned capacity=std::getenv("COPY_SLOT_WORDS")?std::strtoul(std::getenv("COPY_SLOT_WORDS"),nullptr,0):2048;
        if(capacity<32 || capacity>6144)throw std::runtime_error("invalid slot size");
        auto pack=[&](const std::vector<InitRecord>& input) {
            std::vector<Range> ranges;
            for(size_t i=0;i<input.size();i++) {
                const auto& rec=input[i];
                bool pair=rec.strb==0xffffffffu && i+1<input.size() && input[i+1].strb==1 && input[i+1].addr==rec.addr+64;
                if(rec.strb!=0xffffffffu)throw std::runtime_error("unpaired sparse byte");
                unsigned width=pair?9:8,stride=pair?128:32;
                if(ranges.empty() || ranges.back().mx!=pair || ranges.back().addr+(ranges.back().data.size()/width)*stride!=rec.addr)
                    ranges.push_back({rec.addr,pair,{}});
                for(auto value:rec.words)ranges.back().data.push_back(value);
                if(pair){ranges.back().data.push_back(input[++i].words[0]);++paired_records;}
            }
            std::vector<Chunk> packed(1);
            for(const auto& range:ranges) {
                unsigned width=range.mx?9:8,stride=range.mx?128:32;
                size_t offset=0,blocks=range.data.size()/width;
                while(offset<blocks) {
                    size_t fit=(capacity-packed.back().words.size()>2)?(capacity-packed.back().words.size()-2)/width:0;
                    if(!fit){packed.emplace_back();continue;}
                    size_t n=std::min(fit,blocks-offset);
                    auto& c=packed.back();c.words.push_back((range.addr+offset*stride)|(range.mx?0x80000000u:0));c.words.push_back(n);
                    c.words.insert(c.words.end(),range.data.begin()+offset*width,range.data.begin()+(offset+n)*width);
                    ++c.segments;++packed_records;offset+=n;
                }
            }
            return packed;
        };
        if(!pipeline) {
            auto chunks=pack(records);
            for(size_t c=0;c<chunks.size();c++) {
                unsigned slot=c%2;waitSlot(slot);uint32_t addr=0x90000000+slot*0x8000;
                hostSupply(addr,chunks[c].words);
                hostWrite(0x9000fff0+4*slot,chunks[c].segments);
            }
            unsigned next=chunks.size()%2;waitSlot(next);hostWrite(0x9000fff0+4*next,0xffffffff);
        } else {
            constexpr uint32_t desc_base=0x1000,desc_bytes=133*128;
            unsigned prefix_descriptors=std::getenv("COPY_PREFIX_DESCRIPTORS")?
                std::strtoul(std::getenv("COPY_PREFIX_DESCRIPTORS"),nullptr,0):1;
            uint32_t prefix_data_end=std::getenv("COPY_PREFIX_DATA_END")?
                std::strtoul(std::getenv("COPY_PREFIX_DATA_END"),nullptr,0):0x14000;
            if(prefix_descriptors>133 || prefix_data_end>0x20000)
                throw std::runtime_error("invalid pipeline prefix configuration");
            std::vector<InitRecord> prefix_desc,prefix_data,suffix_desc,suffix_data;
            for(const auto& rec:records) {
                bool desc=rec.addr>=desc_base && rec.addr<desc_base+desc_bytes;
                if(desc && rec.addr<desc_base+prefix_descriptors*128)prefix_desc.push_back(rec);
                else if(!desc && rec.addr>=0x8000 && rec.addr<prefix_data_end)prefix_data.push_back(rec);
                else if(desc)suffix_desc.push_back(rec);
                else suffix_data.push_back(rec);
            }
            std::vector<InitRecord> prefix=prefix_desc;
            prefix.insert(prefix.end(),prefix_data.begin(),prefix_data.end());
            std::vector<InitRecord> suffix;
            if(prefix_descriptors==1 && prefix_data_end==0x14000) {
                // Release each descriptor only after every host-owned source it
                // can consume is in shared SRAM.  The sequencer separately gates
                // descriptor fetch on the final-ID commit, so this ordering is a
                // hardware visibility contract rather than a timing assumption.
                auto releaseData=[&](uint32_t lo,uint32_t hi) {
                    std::vector<InitRecord> keep;
                    for(const auto& rec:suffix_data) {
                        if(rec.addr>=lo && rec.addr<hi)suffix.push_back(rec);
                        else keep.push_back(rec);
                    }
                    suffix_data.swap(keep);
                };
                auto releaseDesc=[&](unsigned first,unsigned last) {
                    std::vector<InitRecord> keep;
                    for(const auto& rec:suffix_desc) {
                        unsigned index=(rec.addr-desc_base)/128;
                        if(index>=first && index<last)suffix.push_back(rec);
                        else keep.push_back(rec);
                    }
                    suffix_desc.swap(keep);
                };
                releaseData(0x14000,0x18000); releaseDesc(1,2);       // Wk
                releaseData(0x18000,0x1c000); releaseDesc(2,7);       // Wv, QK/PV
                releaseData(0x1c000,0x20000); releaseDesc(7,8);       // Wc
                releaseData(0x61000,0x64200);                         // LN1 residual
                releaseData(0x7d000,0x7d200); releaseDesc(8,10);      // LN1 params
                releaseData(0x6c000,0x7c000);                         // W1
                releaseData(0x7c000,0x7c200); releaseDesc(10,25);     // FFN1 bias
                releaseData(0x51000,0x61000);                         // W2
                releaseData(0x7d400,0x7d600); releaseDesc(25,27);     // LN2 params
                releaseDesc(27,133);                                  // FFN2 stream
                if(!suffix_data.empty() || !suffix_desc.empty())
                    throw std::runtime_error("unreleased records in dependency schedule");
            } else {
                // Legacy wide-prefix schedule retained for controlled comparisons.
                auto first_use=[](uint32_t addr) {
                    if(addr>=0x1c000 && addr<0x20000)return 0;
                    if(addr>=0x7d000 && addr<0x7d200)return 1;
                    if(addr>=0x61000 && addr<0x64200)return 2;
                    if(addr>=0x6c000 && addr<0x7c000)return 3;
                    if(addr>=0x7c000 && addr<0x7c200)return 4;
                    if(addr>=0x51000 && addr<0x61000)return 5;
                    if(addr>=0x7d400 && addr<0x7d600)return 6;
                    return 7;
                };
                std::stable_sort(suffix_data.begin(),suffix_data.end(),[&](const auto& a,const auto& b) {
                    return first_use(a.addr)<first_use(b.addr);
                });
                suffix=suffix_desc;
                suffix.insert(suffix.end(),suffix_data.begin(),suffix_data.end());
            }
            std::vector<InitRecord> ordered=prefix;
            ordered.insert(ordered.end(),suffix.begin(),suffix.end());
            if(ordered.size()!=records.size())throw std::runtime_error("pipeline record scheduling lost data");
            setCopyExpected(ordered);
            auto chunks=pack(prefix);size_t prefix_chunks=chunks.size();
            auto tail=pack(suffix);chunks.insert(chunks.end(),tail.begin(),tail.end());
            if(prefix_chunks==0 || prefix_chunks>=chunks.size())throw std::runtime_error("pipeline requires non-empty prefix and suffix");
            hostWrite(0x9000fff8,static_cast<uint32_t>(prefix_chunks));
            std::cout << "COPY_PIPELINE chunks=" << chunks.size() << " prefix_chunks=" << prefix_chunks
                      << " prefix_descriptors=" << prefix_descriptors << " prefix_data_end=0x" << std::hex
                      << prefix_data_end << std::dec << "\n";
            for(size_t c=0;c<chunks.size();c++) {
                unsigned slot=c%2;waitSlot(slot);uint32_t addr=0x90000000+slot*0x8000;
                hostSupply(addr,chunks[c].words);
                hostWrite(0x9000fff0+4*slot,chunks[c].segments);
            }
            unsigned next=chunks.size()%2;waitSlot(next);hostWrite(0x9000fff0+4*next,0xffffffff);
        }
        auto start=cycles;
        while(cpu_copy_writes<expected_copy.size()){tick();if(cycles-start>1000000)throw std::runtime_error("range copy timeout");}
        copy_done_cycle=cycles;
    }

    void feedCompact(const std::vector<InitRecord>& records,bool overlap) {
        struct Chunk {std::vector<uint32_t> words;unsigned records=0;};
        std::vector<Chunk> chunks(1);
        for(size_t i=0;i<records.size();i++) {
            const auto& rec=records[i];std::vector<uint32_t> packet;
            bool pair=rec.strb==0xffffffffu && i+1<records.size() && records[i+1].strb==1 && records[i+1].addr==rec.addr+64;
            if(rec.strb==1)packet={rec.addr|0x40000000u,rec.words[0]};
            else {
                if(rec.strb!=0xffffffffu)throw std::runtime_error("compact mask unsupported");
                packet.push_back(rec.addr|(pair?0x80000000u:0));
                for(auto w:rec.words)packet.push_back(w);
                if(pair){packet.push_back(records[++i].words[0]);++paired_records;}
            }
            if(chunks.back().words.size()+packet.size()>6144)chunks.emplace_back();
            chunks.back().words.insert(chunks.back().words.end(),packet.begin(),packet.end());
            ++chunks.back().records;++packed_records;
        }
        for(size_t c=0;c<chunks.size();c++) {
            unsigned slot=c%2;waitSlot(slot);uint32_t addr=0x90000000+slot*0x8000;
            hostSupply(addr,chunks[c].words);
            hostWrite(0x9000fff0+4*slot,chunks[c].records);
            if(!overlap)waitSlot(slot);
        }
        unsigned next=chunks.size()%2;waitSlot(next);hostWrite(0x9000fff0+4*next,0xffffffff);
        auto start=cycles;
        while(cpu_copy_writes<expected_copy.size()){tick();if(cycles-start>1000000)throw std::runtime_error("compact incomplete data copy");}
    }
    void feedDtcm(const std::vector<InitRecord>& records) {
        std::string mode=std::getenv("CPU_COPY_MODE")?std::getenv("CPU_COPY_MODE"):"serial";
        if(mode=="serial"){source_words=records.size()*10;packed_records=records.size();feedDtcmSerial(records);}
        else if(mode=="range_overlap")feedRange(records);
        else if(mode=="range_pipeline")feedRange(records,true);
        else feedCompact(records,mode=="compact_overlap");
    }
    void dumpProfile(const std::string& directory)const {
        std::ofstream o(directory+"/profile.json");
        o << "{\"host_service_cycles\":" << host_service_cycles
          << ",\"cpu_copy_pc_cycles\":" << cpu_copy_pc_cycles
          << ",\"cpu_input_wait_pc_cycles\":" << cpu_input_wait_pc_cycles
          << ",\"host_copy_overlap_cycles\":" << host_copy_overlap_cycles
          << ",\"source_words\":" << source_words << ",\"packed_records\":" << packed_records
          << ",\"paired_records\":" << paired_records << ",\"max_host_outstanding\":" << max_host_outstanding << ",\"max_host_outstanding\":" << max_host_outstanding << "}";
        std::ofstream csv(directory+"/timeline.csv");csv << "start,end,mask\n";
        for(auto s:spans)csv << s.start << ',' << s.end << ',' << s.mask << '\n';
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
        startPower();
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
    const uint64_t max_cycles = timeout_env ? std::strtoull(timeout_env, nullptr, 0) : 200000;
    try {
        const auto preload = loadPreload(image_dir + "/e203_sram_preload.hex");
        const auto firmware = loadWords(std::getenv("CPU_COPY_FIRMWARE"));
        Verilated::traceEverOn(true);
        Simulation sim;
        sim.loadFirmware(firmware);
        sim.configureProfile();
        sim.setCopyExpected(preload);
        std::cout << "E203_PRELOAD_PASS records=" << preload.size()
                  << " firmware_words=" << firmware.size() << " cycles=" << sim.cycles << "\n";
        sim.releaseCpu();
        sim.openSysbusTrace(output_dir);
        for(unsigned settle=0;settle<24;settle++)sim.tick();
        sim.feedDtcm(preload);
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
        sim.stopPower();
        sim.dumpProfile(output_dir);
        const uint32_t completion_status = sim.dut.complete_write_data;
        const bool status_ok = (completion_status & 2u) && !(completion_status & 4u);
        bool counts_ok = sim.doorbell_seen && sim.core_start_seen && sim.done_seen &&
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
                    << " descriptors=" << sim.descriptor_reads;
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

        std::ofstream json(output_dir + "/summary.json");
        json << std::setprecision(12) << "{\n"
             << "  \"status\":\"" << (pass ? "E203_RTL_ENCODER_2X2_PASS" : "FAIL") << "\",\n"
             << "  \"configuration\":\"2 MXE x 2 lane, 133 shared-SRAM descriptors\",\n"
             << "  \"control_path\":\"real E203 ITCM firmware -> custom-3 NICE -> mem ICB -> shared-SRAM task sequencer\",\n"
             << "  \"firmware_words\":" << firmware.size() << ",\"preload_records\":" << preload.size() << ",\n"
             << "  \"cpu_copy_writes\":" << sim.cpu_copy_writes << ",\"cpu_copy_bytes\":" << sim.cpu_copy_bytes << ",\"host_dtcm_writes\":" << sim.host_dtcm_writes << ",\n"
             << "  \"descriptor_count\":" << DESCRIPTOR_COUNT
             << ",\"descriptor_reads\":" << sim.descriptor_reads << ",\n"
             << "  \"doorbell_cycle\":" << sim.doorbell_cycle
             << ",\"core_start_cycle\":" << sim.core_start_cycle
             << ",\"done_cycle\":" << sim.done_cycle
             << ",\"complete_cycle\":" << sim.complete_cycle
             << ",\"copy_done_cycle\":" << sim.copy_done_cycle
             << ",\"copy_compute_window_overlap_cycles\":" <<
                    (sim.copy_done_cycle>sim.doorbell_cycle ?
                     std::min(sim.copy_done_cycle,sim.done_cycle)-sim.doorbell_cycle : 0) << ",\n"
             << "  \"doorbell_to_done_cycles\":" << sim.done_cycle - sim.doorbell_cycle
             << ",\"core_cycles\":" << sim.dut.core_cycles
             << ",\"boot_to_complete_cycles\":" << sim.complete_cycle - sim.boot_base << ",\n"
             << "  \"doorbell_to_done_microseconds_150mhz\":" <<
                    static_cast<double>(sim.done_cycle - sim.doorbell_cycle) / 150.0
             << ",\"core_microseconds_150mhz\":" << static_cast<double>(sim.dut.core_cycles) / 150.0
             << ",\"boot_to_complete_microseconds_150mhz\":" <<
                    static_cast<double>(sim.complete_cycle - sim.boot_base) / 150.0 << ",\n"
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
        std::cout << "E203_CYCLES doorbell_to_done=" << sim.done_cycle - sim.doorbell_cycle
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
