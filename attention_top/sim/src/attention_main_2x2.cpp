#include "Vdma_parallel_top.h"
#include "verilated.h"
#if VM_TRACE && VM_TRACE_SAIF
#include "verilated_saif_c.h"
#endif
#include "attention_reference.hpp"

#include <deque>
#include <functional>
#include <iomanip>
#include <iostream>
#include <sstream>

namespace {

using namespace attention_ref;

const int NUM_MXE = 2;
const int LANES = 2;
const uint32_t DESC_ADDR = 0x100;
const uint32_t ZERO_FP32 = 0x08000;
const uint32_t X_BASE = 0x09000;
const uint32_t WQ_BASE = 0x10000;
const uint32_t WK_BASE = 0x14000;
const uint32_t WV_BASE = 0x18000;
const uint32_t Q_FP32 = 0x20000;
const uint32_t K_FP32 = 0x28000;
const uint32_t V_FP32 = 0x30000;
const uint32_t P_FP32 = 0x38000;
const uint32_t O_LO_FP32 = 0x46000;
const uint32_t O_HI_FP32 = 0x4A000;

struct Interval { std::string name, kind; uint64_t start = 0, end = 0; };
struct GemmStats { uint64_t issue = 0, drain = 0, outputs = 0; };
#ifdef ENCODER_FULL
struct TrafficSample {
    uint64_t cycle = 0;
    uint32_t sram_read_addr = 0xFFFFFFFFu;
    uint32_t sram_read_bytes = 0, sram_write_bytes = 0, sram_init_write_bytes = 0;
    int ab_read_bank = -1, ab_write_bank = -1, wb_read_bank = -1, wb_write_bank = -1;
    uint32_t ab_read_bytes = 0, ab_write_bytes = 0, wb_read_bytes = 0, wb_write_bytes = 0;
};
#endif

size_t hardwareIndex(size_t canonical, int kblocks) {
    const size_t line = canonical / kblocks;
    const size_t kb = canonical % kblocks;
    return ((line / 2) * kblocks + kb) * 2 + line % 2;
}

std::vector<std::array<float, BLOCK_SIZE> > canonicalBlocks(const Matrix& matrix, bool weight) {
    std::vector<std::array<float, BLOCK_SIZE> > input;
    const int kblocks = ((weight ? matrix.rows : matrix.cols) + 31) / 32;
    const int lines = weight ? matrix.cols : matrix.rows;
    for (int line = 0; line < lines; ++line) for (int kb = 0; kb < kblocks; ++kb) {
        std::array<float, BLOCK_SIZE> block{};
        for (int e = 0; e < 32; ++e) {
            const int k = kb * 32 + e;
            if (weight) {
                if (k < matrix.rows) block[e] = matrix.at(k, line);
            } else if (k < matrix.cols) block[e] = matrix.at(line, k);
        }
        input.push_back(block);
    }
    return input;
}

PackedOperand makeOfflineOperand(const Matrix& matrix, bool weight, uint32_t base) {
    PackedOperand result;
    result.lines = weight ? matrix.cols : matrix.rows;
    result.k = weight ? matrix.rows : matrix.cols;
    result.kblocks = (result.k + 31) / 32;
    result.base = base;
    result.fill_block_count = static_cast<size_t>((result.lines + 1) / 2) * 2 * result.kblocks;
    const std::vector<std::array<float, BLOCK_SIZE> > values = canonicalBlocks(matrix, weight);
    for (size_t i = 0; i < values.size(); ++i) result.blocks.push_back(quantizeBlockReference(values[i]));
    return result;
}

void appendUint32(std::vector<uint8_t>& bytes, size_t offset, uint32_t value) {
    if (offset + 4 > bytes.size()) throw std::runtime_error("output byte placement overflow");
    for (int b = 0; b < 4; ++b) bytes[offset + b] = (value >> (8 * b)) & 0xFFu;
}

std::vector<uint8_t> matrixBytes(const Matrix& matrix) {
    std::vector<uint8_t> bytes(matrix.data.size() * 4u);
    for (size_t i = 0; i < matrix.data.size(); ++i) appendUint32(bytes, i * 4, floatBits(matrix.data[i]));
    return bytes;
}

class Hardware {
public:
    Vdma_parallel_top* dut;
    uint64_t cycles = 0;
    uint64_t read_grants = 0, write_grants = 0, read_bytes = 0, write_bytes = 0;
    uint64_t quant_blocks = 0, real_quant_blocks = 0, generic_dmas = 0;
    uint64_t adapter_buffer_fills = 0, direct_quant_buffer_fills = 0;
    uint64_t max_quant_outstanding = 0, p_sram_bytes = 0;
    bool compact_g_layout = false;
    uint32_t max_read_bytes_per_cycle = 0, max_write_bytes_per_cycle = 0;
    std::array<uint64_t, 16> softmax_pipeline_events{};
    bool mxe_cmd_accepted = false, softmax_group_cmd_accepted = false;
    bool softmax_fill_accepted = false, softmax_fill_bank = false, softmax_fill_last = false;
    uint8_t softmax_fill_entry = 0;
    std::array<uint32_t, 32> softmax_fill_data{};
    uint32_t softmax_fill_scale = 0;
    bool nice_req_accepted = false, init_wr_accepted = false, gen_wr_accepted = false;
    bool gen_rd_accepted = false, gen_rd_last = false;
    uint32_t gen_rd_keep = 0;
    std::array<uint8_t, 32> gen_rd_bytes{};
    bool mem_wr_accepted = false;
    uint32_t mem_wr_addr = 0, mem_wr_strb = 0;
    std::array<uint32_t, 8> mem_wr_data{};
    bool quant_req_accepted = false, quant_done_seen = false;
    uint8_t quant_done_id = 0;
    bool pack_start_accepted = false, pack_done_seen = false;
    bool weight_start_accepted = false, activation_start_accepted = false;
    bool weight_done_seen = false, activation_done_seen = false;
    std::map<uint32_t, Block> quant_code_writes;
    std::map<uint32_t, uint8_t> quant_scale_writes;
#ifdef ENCODER_FULL
    std::vector<TrafficSample> traffic;
#endif
#ifdef E203_PRELOAD_EXPORT
    struct E203InitRecord {
        uint32_t addr = 0, strb = 0;
        std::array<uint32_t, 8> words{};
    };
    std::vector<E203InitRecord> e203_init_records;
#endif
#if VM_TRACE && VM_TRACE_SAIF
    VerilatedSaifC* saif_ = nullptr;
    void dumpSaif() { saif_->dump(Verilated::time()); }
#else
    void dumpSaif() {}
#endif

    Hardware() : dut(new Vdma_parallel_top) {
#if VM_TRACE && VM_TRACE_SAIF
        const char* saif_path = std::getenv("ENCODER_SAIF_FILE");
        if (!saif_path) throw std::runtime_error("SAIF build requires ENCODER_SAIF_FILE");
        saif_ = new VerilatedSaifC;
        Verilated::traceEverOn(true);
        dut->trace(saif_, 99);
        saif_->open(saif_path);
        if (!saif_->isOpen()) throw std::runtime_error("cannot open SAIF output");
#endif
        clearInputs();
        dut->clk = 0;
        dut->rst_n = 0;
        for (int i = 0; i < 5; ++i) tick(false);
        dut->rst_n = 1;
        for (int i = 0; i < 2; ++i) tick(false);
    }
    ~Hardware() {
        dut->final();
#if VM_TRACE && VM_TRACE_SAIF
        saif_->close();
        delete saif_;
#endif
        delete dut;
    }

    bool offlineScaleAddress(uint32_t addr) const {
        bool in_range = (addr >= X_BASE && addr < Q_FP32);
#ifdef ENCODER_FULL
        if ((addr >= 0x51000u && addr < 0x61000u) ||
            (addr >= 0x6C000u && addr < 0x7C000u))
            return (addr & 127u) == 64u;
        // G uses 256-byte slots.  It shares expired Attention temporary space,
        // so enable this interpretation only after PV/A quantization completes.
        if (compact_g_layout && addr >= 0x38000u && addr < 0x51000u)
            return (addr & 127u) == 64u;
#endif
        return in_range && (addr & 127u) == 64u;
    }

    void tick(bool count = true) {
        dut->clk = 0;
        dut->eval();
        dumpSaif();
        // 3333 + 3334 ps = one exact 6.667 ns, 150 MHz clock period.
        Verilated::timeInc(3333);
#ifdef ENCODER_FULL
        TrafficSample traffic_sample;
        traffic_sample.cycle = cycles;
        if (dut->mxe_valid_in) {
            traffic_sample.ab_read_bank = dut->activation_reuse_buffer_bank;
            traffic_sample.ab_read_bytes = 66;
            traffic_sample.wb_read_bank = dut->weight_reuse_buffer_bank;
            traffic_sample.wb_read_bytes = 66;
        }
        if (dut->dbg_ab_wr_valid) {
            traffic_sample.ab_write_bank = dut->dbg_ab_wr_bank;
            traffic_sample.ab_write_bytes = 66;
        }
        if (dut->dbg_wb_wr_valid) {
            traffic_sample.wb_write_bank = dut->dbg_wb_wr_bank;
            traffic_sample.wb_write_bytes = 66;
        }
#endif
        nice_req_accepted = dut->nice_req_valid && dut->nice_req_ready;
        mxe_cmd_accepted = dut->mxe_cmd_valid && dut->mxe_cmd_ready;
        softmax_group_cmd_accepted = dut->softmax_group_cmd_valid && dut->softmax_group_cmd_ready;
        for (int bit = 0; bit < 16; ++bit)
            if ((dut->dbg_softmax_pipeline_events >> bit) & 1u) ++softmax_pipeline_events[bit];
        softmax_fill_accepted = dut->dbg_softmax_fill_valid;
        softmax_fill_bank = dut->dbg_softmax_fill_bank;
        softmax_fill_last = dut->dbg_softmax_fill_last;
        softmax_fill_entry = dut->dbg_softmax_fill_entry;
        softmax_fill_scale = dut->dbg_softmax_fill_scale;
        for (int word = 0; word < 16; ++word) softmax_fill_data[word] = dut->dbg_softmax_fill_data[word];
        init_wr_accepted = dut->init_wr_valid && dut->init_wr_ready;
        gen_wr_accepted = dut->gen_wr_valid && dut->gen_wr_ready;
        quant_req_accepted = dut->quant_req_valid && dut->quant_req_ready;
        pack_start_accepted = dut->pack_start_valid && dut->pack_start_ready;
        weight_start_accepted = dut->weight_start_valid && dut->weight_start_ready;
        activation_start_accepted = dut->activation_start_valid && dut->activation_start_ready;
        if (dut->nice_rsp_valid && dut->nice_rsp_ready) {
            ++nice_rsp_count_;
            if (dut->nice_rsp_err) throw std::runtime_error("NICE response reported an error");
        }
        if (dut->dbg_mem_rd_valid && dut->dbg_mem_rd_ready) {
            ++read_grants;
            const uint32_t bytes = offlineScaleAddress(dut->dbg_mem_rd_addr) ? 1u : 32u;
            read_bytes += bytes;
            max_read_bytes_per_cycle = std::max(max_read_bytes_per_cycle, bytes);
            if (dut->dbg_mem_rd_addr >= P_FP32 && dut->dbg_mem_rd_addr < O_LO_FP32) p_sram_bytes += bytes;
#ifdef ENCODER_FULL
            traffic_sample.sram_read_addr = dut->dbg_mem_rd_addr;
            traffic_sample.sram_read_bytes = bytes;
#endif
        }
        mem_wr_accepted = dut->dbg_mem_wr_valid && dut->dbg_mem_wr_ready;
        if (mem_wr_accepted) {
            mem_wr_addr = dut->dbg_mem_wr_addr;
            mem_wr_strb = dut->dbg_mem_wr_strb;
            for (int word = 0; word < 8; ++word) mem_wr_data[word] = dut->dbg_mem_wr_data[word];
            ++write_grants;
            const uint32_t bytes = static_cast<uint32_t>(__builtin_popcount(dut->dbg_mem_wr_strb));
            write_bytes += bytes;
            max_write_bytes_per_cycle = std::max(max_write_bytes_per_cycle, bytes);
            if (dut->dbg_mem_wr_addr >= P_FP32 && dut->dbg_mem_wr_addr < O_LO_FP32) p_sram_bytes += bytes;
#ifdef ENCODER_FULL
            traffic_sample.sram_write_bytes = bytes;
#endif
        }
#ifdef ENCODER_FULL
        if (init_wr_accepted)
            traffic_sample.sram_init_write_bytes = static_cast<uint32_t>(__builtin_popcount(dut->init_wr_strb));
#endif
        if (dut->dbg_quant_data_valid && dut->dbg_quant_data_ready) {
            Block block;
            for (int e = 0; e < BLOCK_SIZE; ++e)
                block.codes[e] = (dut->dbg_quant_data[e / 4] >> ((e % 4) * 8)) & 0xFFu;
            quant_code_writes[dut->dbg_quant_data_addr] = block;
        }
        if (dut->dbg_quant_scale_valid && dut->dbg_quant_scale_ready)
            quant_scale_writes[dut->dbg_quant_scale_addr] = dut->dbg_quant_scale;
        gen_rd_accepted = dut->gen_rd_valid && dut->gen_rd_ready;
        gen_rd_keep = dut->gen_rd_keep;
        gen_rd_last = dut->gen_rd_last;
        if (gen_rd_accepted) {
            for (int word = 0; word < 8; ++word) {
                const uint32_t value = dut->gen_rd_data[word];
                for (int b = 0; b < 4; ++b) gen_rd_bytes[word * 4 + b] = (value >> (8 * b)) & 0xFFu;
            }
        }
        dut->clk = 1;
        dut->eval();
        dumpSaif();
        Verilated::timeInc(3334);
        quant_done_seen = dut->quant_done_valid;
        quant_done_id = dut->quant_done_block_id;
        pack_done_seen = dut->pack_done_valid;
        weight_done_seen = dut->weight_done_valid;
        activation_done_seen = dut->activation_done_valid;
        max_quant_outstanding = std::max(max_quant_outstanding, static_cast<uint64_t>(dut->quant_outstanding));
        if (dut->quant_error || dut->quant_adapter_error || dut->adapter_rd_error || dut->adapter_wr_error) {
            std::ostringstream message;
            message << "RTL adapter or quantizer protocol error at cycle " << cycles
                    << " quant=" << static_cast<unsigned>(dut->quant_error)
                    << " quant_adapter=" << static_cast<unsigned>(dut->quant_adapter_error)
                    << " rd=" << static_cast<unsigned>(dut->adapter_rd_error)
                    << " wr=" << static_cast<unsigned>(dut->adapter_wr_error)
                    << " mem_wr_valid=" << static_cast<unsigned>(dut->dbg_mem_wr_valid)
                    << " mem_wr_addr=0x" << std::hex << dut->dbg_mem_wr_addr << std::dec
                    << " mem_rd_addr=0x" << std::hex << dut->dbg_mem_rd_addr << std::dec;
#ifdef ENCODER_E1
            message << " e1_tag=" << dut->e1_dbg_tag
                    << " e1_outputs=" << dut->e1_dbg_output_count
                    << " e1_last=" << static_cast<unsigned>(dut->e1_dbg_last);
#endif
            throw std::runtime_error(message.str());
        }
        if (dut->pack_error_valid || dut->pack_fill_collision) {
            std::ostringstream message;
            message << "direct quantizer packer error at cycle " << cycles
                    << " config=" << static_cast<unsigned>(dut->pack_error_valid)
                    << " collision=" << static_cast<unsigned>(dut->pack_fill_collision)
                    << " count=" << dut->pack_block_count
                    << " bank=" << static_cast<unsigned>(dut->pack_dst_bank)
                    << " entry=" << static_cast<unsigned>(dut->pack_dst_entry)
                    << " active_bank=" << static_cast<unsigned>(dut->activation_reuse_buffer_bank);
            throw std::runtime_error(message.str());
        }
        if (dut->weight_error_valid || dut->activation_error_valid) {
            std::ostringstream message;
            message << "reuse-buffer adapter error at cycle " << cycles
                    << " weight=" << static_cast<unsigned>(dut->weight_error_valid)
                    << " code=" << static_cast<unsigned>(dut->weight_error_code)
                    << " addr=0x" << std::hex << dut->weight_error_addr
                    << " activation=" << std::dec << static_cast<unsigned>(dut->activation_error_valid)
                    << " code=" << static_cast<unsigned>(dut->activation_error_code)
                    << " addr=0x" << std::hex << dut->activation_error_addr
                    << " cfg_src=0x" << dut->weight_src_base
                    << " cfg_dst_bank=" << std::dec << static_cast<unsigned>(dut->weight_dst_bank)
                    << " active_bank=" << static_cast<unsigned>(dut->weight_reuse_buffer_bank);
            throw std::runtime_error(message.str());
        }
        if (dut->softmax_error) {
            std::ostringstream message;
            message << "Softmax RTL numeric/protocol error at cycle " << cycles
                    << ", flags=0x" << std::hex << dut->dbg_softmax_error_flags
                    << ", fx_rg=" << std::dec << static_cast<unsigned>(dut->dbg_fx_result_row_group)
                    << ", fx_nt=" << static_cast<unsigned>(dut->dbg_fx_result_col_tile)
                    << ", entries=" << static_cast<unsigned>(dut->dbg_softmax_fill_entry);
            throw std::runtime_error(message.str());
        }
        if (dut->error_pending) throw std::runtime_error("Generic DMA error pending");
        dut->clk = 0;
        dut->eval();
        if (count) {
#ifdef ENCODER_FULL
            traffic.push_back(traffic_sample);
#endif
            ++cycles;
        }
    }

    uint32_t makeInst(uint8_t funct3) const { return (static_cast<uint32_t>(funct3) << 12) | 0x7Bu; }

    void niceExec(uint8_t funct3, uint32_t rs1, uint32_t rs2 = 0) {
        const uint64_t old_responses = nice_rsp_count_;
        dut->nice_req_inst = makeInst(funct3);
        dut->nice_req_rs1 = rs1;
        dut->nice_req_rs2 = rs2;
        dut->nice_req_valid = 1;
        int guard = 0;
        do { tick(); if (++guard > 200) throw std::runtime_error("NICE request timeout"); } while (!nice_req_accepted);
        dut->nice_req_valid = 0;
        guard = 0;
        while (nice_rsp_count_ == old_responses) {
            tick();
            if (++guard > 200) throw std::runtime_error("NICE response timeout");
        }
    }

    void initWrite(uint32_t addr, const std::array<uint32_t, 8>& words, uint32_t strb = 0xFFFFFFFFu) {
#ifdef E203_PRELOAD_EXPORT
        E203InitRecord record;
        record.addr = addr;
        record.strb = strb;
        record.words = words;
        e203_init_records.push_back(record);
#endif
        dut->init_wr_addr = addr;
        dut->init_wr_strb = strb;
        for (int i = 0; i < 8; ++i) dut->init_wr_data[i] = words[i];
        dut->init_wr_valid = 1;
        int guard = 0;
        do { tick(); if (++guard > 200) throw std::runtime_error("SRAM initialization write timeout"); } while (!init_wr_accepted);
        dut->init_wr_valid = 0;
        dut->init_wr_strb = 0;
    }

    void configureGenericWrite(uint32_t dst, size_t bytes) {
        if (!bytes || bytes > 65535 || (bytes & 31u)) throw std::runtime_error("invalid streaming Generic write size");
        clearCompletion();
        std::array<uint32_t, 8> words{};
        words[0] = 0;
        words[1] = dst;
        words[2] = (1u << 16) | static_cast<uint16_t>(bytes);
        words[5] = (static_cast<uint32_t>(next_desc_id_++) << 16) | 0x00F8u;
        initWrite(DESC_ADDR, words);
        doorbell();
    }

    std::vector<uint8_t> genericRead(uint32_t src, size_t bytes) {
        if (!bytes || (bytes & 31u)) throw std::runtime_error("Generic read length must be a nonzero multiple of 32");
        clearCompletion();
        std::array<uint32_t, 8> words{};
        words[0] = src;
        words[1] = 0;
        words[2] = (1u << 16) | static_cast<uint16_t>(bytes);
        words[5] = (static_cast<uint32_t>(next_desc_id_++) << 16) | 0x00F0u;
        initWrite(DESC_ADDR, words);
        doorbell();
        dut->gen_rd_ready = 1;
        std::vector<uint8_t> result;
        int guard = 0;
        while (!dut->done_pending || result.size() < bytes) {
            tick();
            if (gen_rd_accepted)
                for (int b = 0; b < 32; ++b) if ((gen_rd_keep >> b) & 1u) result.push_back(gen_rd_bytes[b]);
            if (++guard > 200000) throw std::runtime_error("Generic readback timeout");
        }
        dut->gen_rd_ready = 0;
        ++generic_dmas;
        if (result.size() != bytes) throw std::runtime_error("Generic readback byte count mismatch");
        return result;
    }

private:
    uint64_t nice_rsp_count_ = 0;
    uint16_t next_desc_id_ = 1;

    void clearCompletion() {
        niceExec(6, 6);
        if (dut->done_pending) throw std::runtime_error("NICE completion clear failed");
    }
    void doorbell() { niceExec(7, DESC_ADDR); }

    void clearInputs() {
        dut->nice_req_valid = 0;
        dut->nice_req_inst = 0;
        dut->nice_req_rs1 = 0;
        dut->nice_req_rs2 = 0;
        dut->nice_rsp_ready = 1;
        dut->irq_enable = 0;
        dut->weight_start_valid = 0;
        dut->weight_src_base = 0;
        dut->weight_src_stride = 128;
        dut->weight_block_count = 0;
        dut->weight_dst_bank = 0;
        dut->weight_dst_entry = 0;
        dut->weight_priority = 0;
        dut->weight_abort = 0;
        dut->activation_start_valid = 0;
        dut->activation_src_base = 0;
        dut->activation_src_stride = 128;
        dut->activation_block_count = 0;
        dut->activation_dst_bank = 0;
        dut->activation_dst_entry = 0;
        dut->activation_priority = 0;
        dut->activation_abort = 0;
        dut->quant_req_valid = 0;
        dut->quant_req_src_addr = 0;
        dut->quant_req_dst_data_addr = 0;
        dut->quant_req_dst_scale_addr = 0;
        dut->quant_req_valid_len = 0;
        dut->quant_req_block_id = 0;
        dut->quant_req_last = 0;
        dut->quant_rd_priority = 0;
        dut->pack_start_valid = 0;
        dut->pack_block_count = 0;
        dut->pack_dst_is_weight = 0;
        dut->pack_dst_bank = 0;
        dut->pack_dst_entry = 0;
        dut->pack_abort = 0;
        dut->mxe_valid_in = 0;
        dut->mxe_last_in = 0;
        dut->mxe_cmd_valid = 0;
        dut->mxe_result_fmt = 0;
        dut->mxe_tile_row_group = 0;
        dut->mxe_tile_col_tile = 0;
        dut->mxe_tile_row_valid = 0;
        dut->mxe_tile_col_valid = 0;
        dut->mxe_tile_last = 0;
        dut->softmax_group_cmd_valid = 0;
        dut->softmax_group_cmd_row_group = 0;
        dut->softmax_dst_bank = 0;
        dut->activation_reuse_buffer_bank = 1;
        dut->activation_reuse_buffer_rd_base = 0;
        dut->weight_reuse_buffer_bank = 1;
        dut->weight_reuse_buffer_rd_base = 0;
        dut->gen_rd_ready = 0;
        dut->gen_wr_valid = 0;
        dut->gen_wr_last = 0;
        dut->gen_wr_strb = 0;
        for (int i = 0; i < 8; ++i) {
            dut->gen_wr_data[i] = 0;
            dut->init_wr_data[i] = 0;
        }
        dut->init_wr_valid = 0;
        dut->init_wr_addr = 0;
        dut->init_wr_strb = 0;
#ifdef ENCODER_E1
        dut->e1_start_valid = 0;
        dut->e1_bias_base = 0;
        dut->e1_residual_base = 0;
        dut->e1_dst_base = 0;
        dut->e1_residual_fx16 = 0;
#endif
#ifdef ENCODER_N6
        dut->n6_start_valid = 0;
        dut->n6_param_base = 0;
        dut->n6_x_base = 0;
#endif
#ifdef ENCODER_FULL
        dut->n6_y_dst_base = 0;
        dut->n6_entry_dst_base = 0;
        dut->n6_entry_to_sram = 0;
        dut->n6_dst_bank = 0;
        dut->ffn1_start_valid = 0;
        dut->ffn1_bias_base = 0;
#ifdef ENCODER_GELU_RTL
        dut->ffn1_spill_base = 0;
        dut->ffn1_g_sram_mode = 0;
        dut->ffn1_g_sram_base = 0;
        dut->ffn1_row_group_base = 0;
        dut->ffn1_dst_bank = 0;
        dut->ffn1_dst_entry = 0;
        dut->ffn1_entry_count = 0;
        dut->ffn1_col_tile_count = 64;
        dut->ffn1_sram_entry_base = 0;
        dut->ffn1_fill_enable = 0;
#endif
#endif
    }
};

void preloadOperand(Hardware& hw, const PackedOperand& operand) {
    for (size_t hw_index = 0; hw_index < operand.fill_block_count; ++hw_index) {
        const size_t group = hw_index / (2 * operand.kblocks);
        const size_t rem = hw_index % (2 * operand.kblocks);
        const size_t kb = rem / 2, lane = rem % 2;
        const size_t line = group * 2 + lane;
        Block block;
        if (line < static_cast<size_t>(operand.lines)) block = operand.blocks[line * operand.kblocks + kb];
        std::array<uint32_t, 8> data{};
        for (int e = 0; e < 32; ++e) data[e / 4] |= static_cast<uint32_t>(block.codes[e]) << ((e % 4) * 8);
        hw.initWrite(operand.base + hw_index * 128u, data);
        std::array<uint32_t, 8> scale{};
        scale[0] = block.scale;
        hw.initWrite(operand.base + hw_index * 128u + 64u, scale, 1u);
    }
}

class GenericWriteJob {
public:
    std::string name;
    std::vector<uint8_t> bytes;
    size_t pos = 0, available = 0;
    bool active = false, done = false;
    uint64_t start = 0, end = 0;

    GenericWriteJob(Hardware& hw, std::vector<Interval>& intervals) : hw_(hw), intervals_(intervals) {}
    void configure(const std::string& job_name, uint32_t dst, size_t size) {
        name = job_name;
        bytes.assign(size, 0);
        pos = available = 0;
        active = true;
        done = false;
        start = hw_.cycles;
        hw_.configureGenericWrite(dst, size);
    }
    void drive() {
        hw_.dut->gen_wr_valid = 0;
        hw_.dut->gen_wr_last = 0;
        hw_.dut->gen_wr_strb = 0;
        if (!active || done || pos >= bytes.size() || pos >= available) return;
        const size_t beat = pos / 32;
        hw_.dut->gen_wr_valid = 1;
        hw_.dut->gen_wr_last = pos + 32 == bytes.size();
        hw_.dut->gen_wr_strb = 0xFFFFFFFFu;
        for (int word = 0; word < 8; ++word) {
            uint32_t value = 0;
            for (int b = 0; b < 4; ++b) value |= static_cast<uint32_t>(bytes[beat * 32 + word * 4 + b]) << (8 * b);
            hw_.dut->gen_wr_data[word] = value;
        }
    }
    void update() {
        if (!active || done) return;
        if (hw_.gen_wr_accepted) pos += 32;
        if (pos == bytes.size() && hw_.dut->done_pending) {
            done = true;
            end = hw_.cycles;
            ++hw_.generic_dmas;
            intervals_.push_back(Interval{name, "writeback", start, end});
        }
    }
private:
    Hardware& hw_;
    std::vector<Interval>& intervals_;
};

class FillJob {
public:
    bool active = false, started = false, done = false;
    FillJob(Hardware& hw, std::vector<Interval>& intervals) : hw_(hw), intervals_(intervals) {}
    void configure(const std::string& name, const PackedOperand& operand, bool weight, int bank,
                   int dst_entry = 0, uint32_t source_stride = 128) {
        name_ = name;
        operand_ = &operand;
        weight_ = weight;
        bank_ = bank;
        dst_entry_ = dst_entry;
        source_stride_ = source_stride;
        active = true;
        started = done = false;
        start_ = hw_.cycles;
    }
    void drive() {
        if (weight_) hw_.dut->weight_start_valid = 0;
        else hw_.dut->activation_start_valid = 0;
        if (!active || started || done) return;
        if (weight_) {
            hw_.dut->weight_src_base = operand_->base;
            hw_.dut->weight_src_stride = source_stride_;
            hw_.dut->weight_block_count = operand_->fill_block_count;
            hw_.dut->weight_dst_bank = bank_;
            hw_.dut->weight_dst_entry = dst_entry_;
            hw_.dut->weight_priority = 0;
            hw_.dut->weight_start_valid = 1;
        } else {
            hw_.dut->activation_src_base = operand_->base;
            hw_.dut->activation_src_stride = source_stride_;
            hw_.dut->activation_block_count = operand_->fill_block_count;
            hw_.dut->activation_dst_bank = bank_;
            hw_.dut->activation_dst_entry = dst_entry_;
            hw_.dut->activation_priority = 0;
            hw_.dut->activation_start_valid = 1;
        }
    }
    void update() {
        if (!active || done) return;
        if (weight_ && hw_.weight_start_accepted) started = true;
        if (!weight_ && hw_.activation_start_accepted) started = true;
        if ((weight_ && hw_.weight_done_seen) || (!weight_ && hw_.activation_done_seen)) {
            done = true;
            ++hw_.adapter_buffer_fills;
            intervals_.push_back(Interval{name_, weight_ ? "weight_fill" : "activation_fill", start_, hw_.cycles});
        }
    }
private:
    Hardware& hw_;
    std::vector<Interval>& intervals_;
    const PackedOperand* operand_ = nullptr;
    std::string name_;
    bool weight_ = false;
    int bank_ = 0, dst_entry_ = 0;
    uint32_t source_stride_ = 128;
    uint64_t start_ = 0;
};

class QuantJob {
public:
    bool active = false, pack_started = false, pack_done = false, done = false;
    PackedOperand result;

    QuantJob(Hardware& hw, std::vector<Interval>& intervals) : hw_(hw), intervals_(intervals) {}

    void configure(const std::string& name, const Matrix& matrix, bool weight,
                   uint32_t source_base, GenericWriteJob* source_writer,
                   bool dst_weight, int dst_bank, size_t source_offset = 0,
                   int dst_entry = 0) {
        name_ = name;
        weight_ = weight;
        source_writer_ = source_writer;
        dst_weight_ = dst_weight;
        dst_bank_ = dst_bank;
        dst_entry_ = dst_entry;
        active = true;
        pack_started = pack_done = done = false;
        submitted_ = completed_ = 0;
        start_ = hw_.cycles;
        virtual_base_ = 0x10000000u + virtual_sequence_++ * 0x10000u;
        expected_ = canonicalBlocks(matrix, weight);
        result = PackedOperand();
        result.lines = weight ? matrix.cols : matrix.rows;
        result.k = weight ? matrix.rows : matrix.cols;
        result.kblocks = (result.k + 31) / 32;
        result.base = virtual_base_;
        result.fill_block_count = static_cast<size_t>((result.lines + 1) / 2) * 2 * result.kblocks;
        result.blocks.resize(expected_.size());
        requests_.clear();
        for (size_t hw_index = 0; hw_index < result.fill_block_count; ++hw_index) {
            const size_t group = hw_index / (2 * result.kblocks);
            const size_t rem = hw_index % (2 * result.kblocks);
            const size_t kb = rem / 2, lane = rem % 2;
            const size_t line = group * 2 + lane;
            Request req;
            req.real = line < static_cast<size_t>(result.lines);
            req.dst_data = virtual_base_ + hw_index * 128u;
            req.dst_scale = req.dst_data + 64u;
            if (req.real) {
                req.canonical = line * result.kblocks + kb;
                if (weight) {
                    req.src = source_base + (kb * result.lines + line) * 128u;
                    req.required = source_offset + (kb + 1) * result.lines * 128u;
                } else {
                    req.src = source_base + (line * result.kblocks + kb) * 128u;
                    const size_t rows = std::min(static_cast<size_t>(result.lines), (group + 1) * 2);
                    req.required = source_offset + rows * result.kblocks * 128u;
                }
            } else {
                req.src = ZERO_FP32;
                req.required = 0;
                req.canonical = 0;
            }
            requests_.push_back(req);
        }
    }

    void drive() {
        hw_.dut->pack_start_valid = 0;
        hw_.dut->quant_req_valid = 0;
        hw_.dut->quant_req_last = 0;
        if (!active || done) return;
        if (!pack_started) {
            hw_.dut->pack_start_valid = 1;
            hw_.dut->pack_block_count = requests_.size();
            hw_.dut->pack_dst_is_weight = dst_weight_;
            hw_.dut->pack_dst_bank = dst_bank_;
            hw_.dut->pack_dst_entry = dst_entry_;
            return;
        }
        if (submitted_ >= requests_.size()) return;
        const Request& req = requests_[submitted_];
        if (source_writer_ && source_writer_->pos < req.required) return;
        hw_.dut->quant_req_valid = 1;
        hw_.dut->quant_req_src_addr = req.src;
        hw_.dut->quant_req_dst_data_addr = req.dst_data;
        hw_.dut->quant_req_dst_scale_addr = req.dst_scale;
        hw_.dut->quant_req_valid_len = 32;
        hw_.dut->quant_req_block_id = submitted_ & 0xFFu;
        hw_.dut->quant_req_last = 1;
        hw_.dut->quant_rd_priority = 0;
    }

    void update() {
        if (!active || done) return;
        if (hw_.pack_start_accepted) pack_started = true;
        if (hw_.quant_req_accepted) ++submitted_;
        if (hw_.quant_done_seen) {
            if (completed_ >= requests_.size() || hw_.quant_done_id != (completed_ & 0xFFu) ||
                !hw_.dut->quant_done_last)
                throw std::runtime_error("quantizer completion ID/order mismatch in " + name_);
            ++hw_.quant_blocks;
            if (requests_[completed_].real) ++hw_.real_quant_blocks;
            ++completed_;
        }
        if (hw_.pack_done_seen) {
            pack_done = true;
            ++hw_.direct_quant_buffer_fills;
        }
        if (completed_ == requests_.size() && pack_done) {
            for (size_t hw_index = 0; hw_index < requests_.size(); ++hw_index) {
                const Request& req = requests_[hw_index];
                if (!req.real) continue;
                const auto code = hw_.quant_code_writes.find(req.dst_data);
                const auto scale = hw_.quant_scale_writes.find(req.dst_scale);
                if (code == hw_.quant_code_writes.end() || scale == hw_.quant_scale_writes.end())
                    throw std::runtime_error("missing direct quantizer data/scale in " + name_);
                result.blocks[req.canonical] = code->second;
                result.blocks[req.canonical].scale = scale->second;
            }
            done = true;
            intervals_.push_back(Interval{name_ + "_quant_to_bank", "quant", start_, hw_.cycles});
        }
    }

    void refreshExpected(const Matrix& matrix) {
        const size_t refreshed_size = canonicalBlocks(matrix, weight_).size();
        if (expected_.size() != refreshed_size) {
            std::ostringstream message;
            message << "quantizer reference shape mismatch in " << name_
                    << ": expected=" << expected_.size() << " refreshed=" << refreshed_size
                    << " weight=" << weight_ << " matrix=" << matrix.rows << "x" << matrix.cols;
            throw std::runtime_error(message.str());
        }
        expected_ = canonicalBlocks(matrix, weight_);
    }

    void validateExpected() const {
        if (!done) throw std::runtime_error("quantizer validation before completion in " + name_);
        for (size_t hw_index = 0; hw_index < requests_.size(); ++hw_index) {
            const Request& req = requests_[hw_index];
            if (!req.real) continue;
            if (!(result.blocks[req.canonical] == quantizeBlockReference(expected_[req.canonical])))
                throw std::runtime_error("quantizer bit mismatch in " + name_);
        }
    }

private:
    struct Request {
        uint32_t src = 0, dst_data = 0, dst_scale = 0;
        size_t required = 0, canonical = 0;
        bool real = false;
    };
    Hardware& hw_;
    std::vector<Interval>& intervals_;
    std::string name_;
    bool weight_ = false, dst_weight_ = false;
    int dst_bank_ = 0, dst_entry_ = 0;
    GenericWriteJob* source_writer_ = nullptr;
    std::vector<std::array<float, BLOCK_SIZE> > expected_;
    std::vector<Request> requests_;
    size_t submitted_ = 0, completed_ = 0;
    uint32_t virtual_base_ = 0;
    uint64_t start_ = 0;
    static uint32_t virtual_sequence_;
};

uint32_t QuantJob::virtual_sequence_ = 0;

class SoftmaxRtl {
public:
    PackedOperand result;
    uint64_t entries = 0, bank0_entries = 0, bank1_entries = 0;
    uint64_t p_lo_ready_cycle = 0, p_hi_ready_cycle = 0;

    SoftmaxRtl(Hardware& hw, std::vector<Interval>& intervals) : hw_(hw), intervals_(intervals) {
        result.lines = 99;
        result.k = 99;
        result.kblocks = 4;
        result.fill_block_count = 200;
        result.blocks.resize(99 * 4);
        group_first_.fill(0);
        group_last_.fill(0);
        group_seen_.fill(0);
    }

    void markGroupStart(int row_group) {
        if (row_group < 0 || row_group >= 50) throw std::runtime_error("invalid Softmax row group");
        if (group_first_[row_group] == 0) group_first_[row_group] = hw_.cycles;
    }

    void process() {
        if (!hw_.softmax_fill_accepted) return;
        const int physical = hw_.softmax_fill_entry;
        const bool high = entries >= 128;
        const int entry = physical + (high ? 128 : 0);
        const int pass_entries = high ? 72 : 128;
        if (physical < 0 || physical >= pass_entries || entry >= 200)
            throw std::runtime_error("Softmax Entry address outside current QK half");
        if (entries_[entry].seen) throw std::runtime_error("duplicate Softmax Entry write");
        Entry& captured = entries_[entry];
        captured.seen = true;
        captured.bank = hw_.softmax_fill_bank;
        for (int byte = 0; byte < 64; ++byte)
            captured.data[byte] = (hw_.softmax_fill_data[byte / 4] >> ((byte % 4) * 8)) & 0xFFu;
        const int rg = entry / 4;
        for (int lane = 0; lane < 2; ++lane) {
            captured.scales[lane] = (hw_.softmax_fill_scale >> (lane * 8)) & 0xFFu;
            const int row = rg * 2 + lane;
            const int kb = entry % 4;
            if (row >= 99) continue;
            Block block;
            block.scale = captured.scales[lane];
            for (int e = 0; e < 32; ++e) block.codes[e] = captured.data[lane * 32 + e];
            result.blocks[row * 4 + kb] = block;
        }
        ++entries;
        if (captured.bank) ++bank1_entries; else ++bank0_entries;
        if (group_first_[rg] == 0) group_first_[rg] = hw_.cycles;
        if (++group_seen_[rg] > 4) throw std::runtime_error("Softmax Entry group count exceeded four");
        if (group_seen_[rg] == 4) {
            group_last_[rg] = hw_.cycles;
            intervals_.push_back(Interval{"Softmax_rg" + std::to_string(rg), "softmax_rtl",
                                          group_first_[rg], group_last_[rg]});
            if (rg == 31) p_lo_ready_cycle = hw_.cycles;
            if (rg == 49) {
                p_hi_ready_cycle = hw_.cycles;
                if (!hw_.softmax_fill_last) throw std::runtime_error("last Softmax Entry missing last flag");
            }
        }
        if (hw_.softmax_fill_last != (physical % 4 == 3))
            throw std::runtime_error("Softmax Entry group-last flag/address mismatch");
    }

    bool pLoReady() const { return p_lo_ready_cycle != 0; }
    bool pHiReady() const { return p_hi_ready_cycle != 0; }
    bool done() const { return entries == 200 && pLoReady() && pHiReady(); }
    bool idle() const { return entries == 128 || done(); }

    uint64_t maxGroupII() const {
        uint64_t maximum = 0;
        for (int rg = 1; rg < 50; ++rg) {
            if (!group_last_[rg] || !group_last_[rg - 1]) throw std::runtime_error("missing Softmax group timing");
            maximum = std::max(maximum, group_last_[rg] - group_last_[rg - 1]);
        }
        return maximum;
    }

    Matrix decodeProbabilities() const {
        if (!done()) throw std::runtime_error("decoding incomplete Softmax result");
        Matrix matrix(99, 99);
        for (int row = 0; row < 99; ++row) for (int col = 0; col < 99; ++col)
            matrix.at(row, col) = decodeAt(result, row, col);
        return matrix;
    }

    void dumpEntries(const std::string& path) const {
        if (!done()) throw std::runtime_error("dumping incomplete Softmax result");
        std::ofstream output(path.c_str(), std::ios::binary);
        if (!output) throw std::runtime_error("cannot create Softmax Entry dump: " + path);
        for (const Entry& entry : entries_) {
            output.write(reinterpret_cast<const char*>(entry.data.data()), entry.data.size());
            output.write(reinterpret_cast<const char*>(entry.scales.data()), entry.scales.size());
        }
        if (!output) throw std::runtime_error("failed writing Softmax Entry dump");
    }

private:
    struct Entry {
        std::array<uint8_t, 64> data{};
        std::array<uint8_t, 2> scales{};
        bool seen = false, bank = false;
    };
    Hardware& hw_;
    std::vector<Interval>& intervals_;
    std::array<Entry, 200> entries_{};
    std::array<uint64_t, 50> group_first_{};
    std::array<uint64_t, 50> group_last_{};
    std::array<uint8_t, 50> group_seen_{};
};

struct TileTag { int row_group = 0, col_tile = 0; };
enum OutputLayout { ROW_MAJOR, ROW_PADDED, V_KB_COL };

class GemmJob {
public:
    Matrix output;
    GemmStats stats;
    bool active = false, done = false;
    uint64_t start_cycle = 0, end_cycle = 0, softmax_credit_stalls = 0;

    GemmJob(Hardware& hw, std::vector<Interval>& intervals) : hw_(hw), intervals_(intervals) {}
    void configure(const std::string& name, int m, int n, int k,
                   int activation_bank, int weight_bank,
                   GenericWriteJob* writer, OutputLayout layout,
                   SoftmaxRtl* softmax_rtl = nullptr, int activation_entry_offset = 0,
                   int row_group_offset = 0, int col_tile_offset = 0) {
        name_ = name;
        m_ = m; n_ = n; k_ = k;
        activation_bank_ = activation_bank;
        activation_entry_offset_ = activation_entry_offset;
        row_group_offset_ = row_group_offset;
        col_tile_offset_ = col_tile_offset;
        weight_bank_ = weight_bank;
        writer_ = writer;
        layout_ = layout;
        softmax_ = softmax_rtl;
        fx16_ = softmax_rtl != nullptr;
#ifdef ENCODER_N6
        // Wc and FFN2 select ACC65; their consumer is N6, not Softmax.
        if (name_.compare(0, 2, "Wc") == 0 || name_.compare(0, 4, "FFN2") == 0) fx16_ = true;
#endif
#ifdef ENCODER_GELU_RTL
        // The RTL GELU chain consumes the same raw ACC65 result as N6.
        if (name_.compare(0, 4, "FFN1") == 0) fx16_ = true;
#endif
        output = Matrix(m, n);
        stats = GemmStats();
        active = true;
        done = false;
        issue_ = 0;
        start_ = start_cycle = hw_.cycles;
        end_cycle = 0;
        softmax_credit_stalls = 0;
        cmd_started_ = group_launched_ = false;
        row_groups_ = (m + 1) / 2;
        col_tiles_ = (n + 1) / 2;
        kblocks_ = (k + 31) / 32;
        total_issues_ = static_cast<uint64_t>(row_groups_) * col_tiles_ * kblocks_;
        received_.assign(static_cast<size_t>(row_groups_) * col_tiles_, false);
        pending_.clear();
        hw_.dut->activation_reuse_buffer_bank = activation_bank_;
        hw_.dut->weight_reuse_buffer_bank = weight_bank_;
    }

    void drive() {
        hw_.dut->mxe_valid_in = 0;
        hw_.dut->mxe_last_in = 0;
        hw_.dut->mxe_cmd_valid = 0;
        hw_.dut->mxe_tile_last = 0;
        hw_.dut->softmax_group_cmd_valid = 0;
        issued_this_cycle_ = false;
        if (!active || done) return;
        if (!cmd_started_) {
            hw_.dut->mxe_cmd_valid = 1;
            hw_.dut->mxe_result_fmt = fx16_;
            return;
        }
        if (issue_ >= total_issues_) return;
        const int per_group = col_tiles_ * kblocks_;
        const int rg = issue_ / per_group;
        const int rem = issue_ % per_group;
        const int nt = rem / kblocks_;
        const int kb = rem % kblocks_;
        const bool group_start = softmax_ != nullptr && nt == 0 && kb == 0 && !group_launched_;
        if (group_start) {
            hw_.dut->softmax_group_cmd_valid = 1;
            hw_.dut->softmax_group_cmd_row_group = row_group_offset_ + rg;
            // ready depends on the newly selected row-group active bit.
            // Re-evaluate combinational logic before sampling it at clk=0.
            hw_.dut->eval();
            if (!hw_.dut->softmax_group_cmd_ready) {
                ++softmax_credit_stalls;
                return;
            }
        }
#ifdef ENCODER_N6
        if ((name_.compare(0, 2, "Wc") == 0 || name_.compare(0, 4, "FFN2") == 0) && kb == 0) {
            hw_.dut->eval();
            if (!hw_.dut->n6_issue_ready) {
                ++softmax_credit_stalls;
                return;
            }
        }
#endif
#ifdef ENCODER_GELU_RTL
        if (name_.compare(0, 4, "FFN1") == 0 && kb == 0) {
            hw_.dut->eval();
            if (!hw_.dut->ffn1_issue_ready) {
                ++softmax_credit_stalls;
                return;
            }
        }
#endif
        hw_.dut->activation_reuse_buffer_rd_base = activation_entry_offset_ + rg * kblocks_;
        hw_.dut->weight_reuse_buffer_rd_base = (col_tile_offset_ + nt) * kblocks_;
        hw_.dut->mxe_tile_row_group = row_group_offset_ + rg;
        hw_.dut->mxe_tile_col_tile = col_tile_offset_ + nt;
        hw_.dut->mxe_tile_row_valid = (1u << std::min(2, m_ - rg * 2)) - 1u;
        hw_.dut->mxe_tile_col_valid = (1u << std::min(2, n_ - nt * 2)) - 1u;
        hw_.dut->mxe_tile_last = rg == row_groups_ - 1 && nt == col_tiles_ - 1 && kb == kblocks_ - 1;
        hw_.dut->mxe_valid_in = 1;
        hw_.dut->mxe_last_in = kb == kblocks_ - 1;
        if (kb == kblocks_ - 1) pending_.push_back(TileTag{rg, nt});
        ++issue_;
        ++stats.issue;
        issued_this_cycle_ = true;
        if (nt == col_tiles_ - 1 && kb == kblocks_ - 1) group_launched_ = false;
    }

    void update() {
        if (!active || done) return;
        if (hw_.mxe_cmd_accepted) cmd_started_ = true;
        if (hw_.softmax_group_cmd_accepted) {
            if (!fx16_) throw std::runtime_error("unexpected Softmax group command in " + name_);
            group_launched_ = true;
            softmax_->markGroupStart(hw_.dut->softmax_group_cmd_row_group);
        }
        const bool fx_valid = fx16_ && hw_.dut->dbg_fx_result_valid;
        const bool fp32_valid = !fx16_ && hw_.dut->mxe_valid_out;
        bool n6_acc_valid = false, ffn1_acc_valid = false;
#ifdef ENCODER_N6
        n6_acc_valid = (name_.compare(0, 2, "Wc") == 0 || name_.compare(0, 4, "FFN2") == 0) &&
                       hw_.dut->n6_dbg_acc_q88_valid;
#endif
#ifdef ENCODER_GELU_RTL
        // LN mode suppresses the legacy FX16 valid export.  The FFN1 chain and
        // this completion tracker both consume the unambiguous raw ACC65 valid.
        ffn1_acc_valid = name_.compare(0, 4, "FFN1") == 0 && hw_.dut->dbg_mxe_acc65_valid;
#endif
        if (fx_valid || fp32_valid || n6_acc_valid || ffn1_acc_valid) {
            if (pending_.empty()) throw std::runtime_error("unexpected MXE output in " + name_);
            if (fp32_valid && hw_.dut->mxe_valid_out != 0x3)
                throw std::runtime_error("partial FP32 MXE output in " + name_);
            const TileTag tag = pending_.front();
            pending_.pop_front();
            if (fx_valid && (tag.row_group + row_group_offset_ != hw_.dut->dbg_fx_result_row_group ||
                             tag.col_tile + col_tile_offset_ != hw_.dut->dbg_fx_result_col_tile))
                throw std::runtime_error("FX16 tile metadata mismatch in " + name_);
            if (fx_valid && hw_.dut->dbg_fx_result_error_mask)
                throw std::runtime_error("FX16 conversion error in " + name_);
#ifdef ENCODER_N6
            if (n6_acc_valid && (tag.row_group + row_group_offset_ != hw_.dut->n6_dbg_acc_q88_row_group ||
                                 tag.col_tile + col_tile_offset_ != hw_.dut->n6_dbg_acc_q88_col_tile))
                throw std::runtime_error("N6 ACC65 tile metadata mismatch in " + name_);
#endif
            ++stats.outputs;
            for (int mxe = 0; mxe < 2; ++mxe) for (int lane = 0; lane < 2; ++lane) {
                const int row = tag.row_group * 2 + mxe;
                const int col = tag.col_tile * 2 + lane;
                if (row >= m_ || col >= n_) continue;
                if (fx_valid || n6_acc_valid || ffn1_acc_valid) {
                    const int bit = (mxe * 2 + lane) * 16;
                    uint16_t raw = (hw_.dut->dbg_fx_result_data >> bit) & 0xFFFFu;
#ifdef ENCODER_N6
                    if (n6_acc_valid)
                        raw = (hw_.dut->n6_dbg_acc_q88_data >> bit) & 0xFFFFu;
#endif
                    output.at(row, col) = static_cast<int16_t>(raw) / 256.0f;
                } else {
                    const uint32_t bits = hw_.dut->mxe_data_out[mxe * 2 + lane];
                    output.at(row, col) = bitsFloat(bits);
                    if (writer_) {
                        size_t offset = 0;
                        if (layout_ == V_KB_COL) {
                            const int kb = row / 32, e = row % 32;
                            offset = (static_cast<size_t>(kb) * n_ + col) * 128 + e * 4;
                        } else {
                            const int row_stride = layout_ == ROW_PADDED ? kblocks_ * 128 : n_ * 4;
                            offset = static_cast<size_t>(row) * row_stride + col * 4;
                        }
                        appendUint32(writer_->bytes, offset, bits);
                    }
                }
            }
            const size_t tile_index = static_cast<size_t>(tag.row_group) * col_tiles_ + tag.col_tile;
            if (received_[tile_index]) throw std::runtime_error("duplicate MXE output tile in " + name_);
            received_[tile_index] = true;
            if (!fx16_) completeRowGroup(tag.row_group);
        }
        if (!issued_this_cycle_ && !pending_.empty()) ++stats.drain;
        if (issue_ == total_issues_ && pending_.empty()) {
            done = true;
            end_cycle = hw_.cycles;
            intervals_.push_back(Interval{name_ + "_mxe", "mxe", start_, end_cycle});
        }
    }

private:
    Hardware& hw_;
    std::vector<Interval>& intervals_;
    std::string name_;
    int m_ = 0, n_ = 0, k_ = 0, activation_bank_ = 0, weight_bank_ = 0;
    int activation_entry_offset_ = 0, row_group_offset_ = 0, col_tile_offset_ = 0;
    int row_groups_ = 0, col_tiles_ = 0, kblocks_ = 0;
    uint64_t issue_ = 0, total_issues_ = 0, start_ = 0;
    GenericWriteJob* writer_ = nullptr;
    OutputLayout layout_ = ROW_MAJOR;
    SoftmaxRtl* softmax_ = nullptr;
    std::deque<TileTag> pending_;
    std::vector<bool> received_;
    bool issued_this_cycle_ = false, fx16_ = false, cmd_started_ = false, group_launched_ = false;

    void completeRowGroup(int rg) {
        if (!writer_) return;
        bool group_complete = true;
        for (int nt = 0; nt < col_tiles_; ++nt)
            group_complete = group_complete && received_[static_cast<size_t>(rg) * col_tiles_ + nt];
        if (!group_complete) return;
        if (layout_ == V_KB_COL) {
            const int completed_kblocks = rg == row_groups_ - 1 ? (m_ + 31) / 32 : (rg + 1) / 16;
            writer_->available = static_cast<size_t>(completed_kblocks) * n_ * 128;
        } else {
            const int row_stride = layout_ == ROW_PADDED ? kblocks_ * 128 : n_ * 4;
            writer_->available = static_cast<size_t>(std::min(m_, (rg + 1) * 2)) * row_stride;
        }
    }
};

class Scheduler {
public:
    GemmJob* gemm = nullptr;
    GenericWriteJob* writer = nullptr;
    QuantJob* quant = nullptr;
    FillJob* weight_fill = nullptr;
    FillJob* activation_fill = nullptr;
    SoftmaxRtl* softmax = nullptr;

    Scheduler(Hardware& hw) : hw_(hw) {}
    void step() {
        if (writer) writer->drive();
        else {
            hw_.dut->gen_wr_valid = 0;
            hw_.dut->gen_wr_last = 0;
            hw_.dut->gen_wr_strb = 0;
        }
        if (gemm) gemm->drive();
        else {
            hw_.dut->mxe_valid_in = 0;
            hw_.dut->mxe_last_in = 0;
            hw_.dut->mxe_cmd_valid = 0;
            hw_.dut->mxe_tile_last = 0;
            hw_.dut->softmax_group_cmd_valid = 0;
        }
        if (quant) quant->drive();
        else { hw_.dut->quant_req_valid = 0; hw_.dut->quant_req_last = 0; hw_.dut->pack_start_valid = 0; }
        if (weight_fill) weight_fill->drive(); else hw_.dut->weight_start_valid = 0;
        if (activation_fill) activation_fill->drive(); else hw_.dut->activation_start_valid = 0;
        hw_.tick();
        if (writer) writer->update();
        if (gemm) gemm->update();
        if (quant) quant->update();
        if (weight_fill) weight_fill->update();
        if (activation_fill) activation_fill->update();
        if (softmax) softmax->process();
    }
    void runUntil(const std::function<bool()>& predicate, const std::function<void()>& on_cycle = {}) {
        uint64_t guard = 0;
        while (!predicate()) {
            step();
            if (on_cycle) on_cycle();
            if (++guard > 300000) {
                std::ostringstream message;
                message << "parallel scheduler timeout at cycle " << hw_.cycles
                        << " task_start=" << (gemm ? gemm->start_cycle : 0)
                        << " cmd_ready=" << static_cast<unsigned>(hw_.dut->mxe_cmd_ready);
#ifdef ENCODER_GELU_RTL
                message << " ffn1_start_ready=" << static_cast<unsigned>(hw_.dut->ffn1_start_ready)
                        << " ffn1_busy=" << static_cast<unsigned>(hw_.dut->ffn1_busy)
                        << " ffn1_status=0x" << std::hex << hw_.dut->ffn1_dbg_tag << std::dec
                        << " ffn1_drops=" << hw_.dut->ffn1_dbg_tile_drops
                        << " ffn1_outputs=" << hw_.dut->ffn1_dbg_output_count;
#endif
                if (writer) message << "; writer=" << writer->name << " done=" << writer->done
                                    << " pos=" << writer->pos << " available=" << writer->available
                                    << " size=" << writer->bytes.size();
                if (gemm) message << "; gemm_done=" << gemm->done << " outputs=" << gemm->stats.outputs
                                  << " issue=" << gemm->stats.issue;
                if (quant) message << "; quant_done=" << quant->done << " pack_started=" << quant->pack_started
                                   << " pack_done=" << quant->pack_done;
                if (weight_fill) message << "; weight_fill_done=" << weight_fill->done;
                if (activation_fill) message << "; activation_fill_done=" << activation_fill->done;
                if (softmax) message << "; softmax_idle=" << softmax->idle()
                                     << " entries=" << softmax->entries
                                     << " banks=" << softmax->bank0_entries << "/" << softmax->bank1_entries
                                     << " ready=" << softmax->p_lo_ready_cycle << "/" << softmax->p_hi_ready_cycle
                                     << " credit=" << static_cast<unsigned>(hw_.dut->softmax_credit_available)
                                     << " busy=" << static_cast<unsigned>(hw_.dut->softmax_busy);
#ifdef ENCODER_N6
                message << "; n6_acc=" << hw_.dut->n6_dbg_acc_received
                        << " x_lines=" << hw_.dut->n6_dbg_x_lines
                        << " residual=" << hw_.dut->n6_dbg_residual_beats
                        << " credit=" << static_cast<unsigned>(hw_.dut->n6_dbg_credit_used)
                        << " max_credit=" << static_cast<unsigned>(hw_.dut->n6_dbg_max_credit_used)
                        << " drops=" << hw_.dut->n6_dbg_tile_drops
                        << " busy=" << static_cast<unsigned>(hw_.dut->n6_busy)
                        << " error=" << static_cast<unsigned>(hw_.dut->n6_error_valid);
#endif
                throw std::runtime_error(message.str());
            }
        }
    }
private:
    Hardware& hw_;
};

struct Phase {
    std::string name;
    uint64_t start = 0, cycles = 0, read_grants = 0, write_grants = 0, read_bytes = 0, write_bytes = 0;
};

class PhaseMeasure {
public:
    PhaseMeasure(Hardware& hw, const std::string& name) : hw_(hw) {
        phase_.name = name;
        phase_.start = hw.cycles;
        start_cycle_ = hw.cycles;
        read_grants_ = hw.read_grants;
        write_grants_ = hw.write_grants;
        read_bytes_ = hw.read_bytes;
        write_bytes_ = hw.write_bytes;
    }
    Phase finish() {
        phase_.cycles = hw_.cycles - start_cycle_;
        phase_.read_grants = hw_.read_grants - read_grants_;
        phase_.write_grants = hw_.write_grants - write_grants_;
        phase_.read_bytes = hw_.read_bytes - read_bytes_;
        phase_.write_bytes = hw_.write_bytes - write_bytes_;
        return phase_;
    }
private:
    Hardware& hw_;
    Phase phase_;
    uint64_t start_cycle_ = 0, read_grants_ = 0, write_grants_ = 0, read_bytes_ = 0, write_bytes_ = 0;
};

std::string jsonError(const ErrorMetrics& e) {
    std::ostringstream out;
    out << std::setprecision(10) << "{\"max_abs\":" << e.max_abs << ",\"rmse\":" << e.rmse
        << ",\"relative_l2\":" << e.relative_l2 << "}";
    return out.str();
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    const std::string input_path = argc > 1 ? argv[1] : "data/kwt1_layer0_attention.bin";
    const std::string output_path = argc > 2 ? argv[2] : "results/attention_results.json";
    try {
        const std::map<std::string, Matrix> tensors = loadInputs(input_path);
        const Matrix& x = tensors.at("X");
        const Matrix& wq = tensors.at("Wq");
        const Matrix& wk = tensors.at("Wk");
        const Matrix& wv = tensors.at("Wv");
        Hardware hw;
        std::vector<Interval> intervals;
        std::vector<Phase> phases;

        const PackedOperand x_mx = makeOfflineOperand(x, false, X_BASE);
        const PackedOperand wq_mx = makeOfflineOperand(wq, true, WQ_BASE);
        const PackedOperand wk_mx = makeOfflineOperand(wk, true, WK_BASE);
        const PackedOperand wv_mx = makeOfflineOperand(wv, true, WV_BASE);

        uint64_t segment_start = hw.cycles;
        {
            std::array<uint32_t, 8> zero{};
            hw.initWrite(ZERO_FP32, zero);
            hw.initWrite(ZERO_FP32 + 64, zero, 1u);
            preloadOperand(hw, x_mx);
            preloadOperand(hw, wq_mx);
            preloadOperand(hw, wk_mx);
            preloadOperand(hw, wv_mx);
        }
        const uint64_t preload_cycles = hw.cycles - segment_start;

        Scheduler scheduler(hw);
        FillJob x_fill(hw, intervals), wq_fill(hw, intervals), wk_fill(hw, intervals), wv_fill(hw, intervals);
        segment_start = hw.cycles;
        x_fill.configure("initial_X_to_AB0", x_mx, false, 0);
        wq_fill.configure("initial_Wq_to_WB0", wq_mx, true, 0);
        scheduler.activation_fill = &x_fill;
        scheduler.weight_fill = &wq_fill;
        scheduler.runUntil([&]() { return x_fill.done && wq_fill.done; });
        const uint64_t initial_fill_cycles = hw.cycles - segment_start;

        const uint64_t core_start = hw.cycles;
        const uint64_t core_read_grants_start = hw.read_grants;
        const uint64_t core_write_grants_start = hw.write_grants;
        const uint64_t core_read_bytes_start = hw.read_bytes;
        const uint64_t core_write_bytes_start = hw.write_bytes;

        GenericWriteJob q_writer(hw, intervals), k_writer(hw, intervals), v_writer(hw, intervals);
        GenericWriteJob o_lo_writer(hw, intervals), o_hi_writer(hw, intervals);
        QuantJob q_quant(hw, intervals), k_quant(hw, intervals), v_quant(hw, intervals);
        GemmJob q_gemm(hw, intervals), k_gemm(hw, intervals), v_gemm(hw, intervals);
        GemmJob qk_gemm(hw, intervals), pv_lo_gemm(hw, intervals), pv_hi_gemm(hw, intervals);
        SoftmaxRtl softmax_rtl(hw, intervals);

        {
            PhaseMeasure phase(hw, "Q_parallel_Wk_prefetch");
            q_writer.configure("Q_streaming_writeback", Q_FP32, 99 * 64 * 4);
            q_gemm.configure("Q", 99, 64, 64, 0, 0, &q_writer, ROW_MAJOR);
            wk_fill.configure("Wk_to_WB1", wk_mx, true, 1);
            scheduler.gemm = &q_gemm;
            scheduler.writer = &q_writer;
            scheduler.quant = nullptr;
            scheduler.weight_fill = &wk_fill;
            scheduler.activation_fill = nullptr;
            scheduler.softmax = nullptr;
            scheduler.runUntil([&]() { return q_gemm.done && q_writer.done && wk_fill.done; });
            phases.push_back(phase.finish());
        }
        {
            PhaseMeasure phase(hw, "K_parallel_Qquant_Wv_prefetch");
            k_writer.configure("K_streaming_writeback", K_FP32, 99 * 64 * 4);
            k_gemm.configure("K", 99, 64, 64, 0, 1, &k_writer, ROW_MAJOR);
            q_quant.configure("Q", q_gemm.output, false, Q_FP32, &q_writer, false, 1);
            wv_fill.configure("Wv_to_WB0", wv_mx, true, 0);
            scheduler.gemm = &k_gemm;
            scheduler.writer = &k_writer;
            scheduler.quant = &q_quant;
            scheduler.weight_fill = &wv_fill;
            scheduler.runUntil([&]() { return k_gemm.done && k_writer.done && wv_fill.done && q_quant.done; });
            phases.push_back(phase.finish());
        }
        {
            PhaseMeasure phase(hw, "V_parallel_Kquant");
            v_writer.configure("V_streaming_writeback", V_FP32, 4 * 64 * 128);
            v_gemm.configure("V", 99, 64, 64, 0, 0, &v_writer, V_KB_COL);
            k_quant.configure("K", k_gemm.output, false, K_FP32, &k_writer, true, 1);
            scheduler.gemm = &v_gemm;
            scheduler.writer = &v_writer;
            scheduler.quant = &k_quant;
            scheduler.weight_fill = nullptr;
            scheduler.runUntil([&]() {
                return v_gemm.done && v_writer.done && k_quant.done;
            });
            phases.push_back(phase.finish());
        }
        {
            PhaseMeasure phase(hw, "QKt_FX16_SoftmaxRTL_Vquant");
            v_quant.configure("V", v_gemm.output, true, V_FP32, &v_writer, true, 0);
            qk_gemm.configure("QKt", 99, 99, 64, 1, 1, nullptr, ROW_MAJOR, &softmax_rtl);
            scheduler.gemm = &qk_gemm;
            scheduler.writer = nullptr;
            scheduler.quant = &v_quant;
            scheduler.softmax = &softmax_rtl;
            scheduler.runUntil([&]() {
                return qk_gemm.done && v_quant.done && softmax_rtl.done();
            });
            phases.push_back(phase.finish());
        }
        {
            PhaseMeasure phase(hw, "PVlo_P_hi_already_ready");
            o_lo_writer.configure("O_lo_streaming_writeback", O_LO_FP32, 64 * 64 * 4);
            pv_lo_gemm.configure("PV_lo", 64, 64, 99, 0, 0, &o_lo_writer, ROW_MAJOR);
            scheduler.gemm = &pv_lo_gemm;
            scheduler.writer = &o_lo_writer;
            scheduler.quant = nullptr;
            scheduler.softmax = &softmax_rtl;
            scheduler.runUntil([&]() {
                return pv_lo_gemm.done && o_lo_writer.done && softmax_rtl.pHiReady();
            });
            phases.push_back(phase.finish());
        }
        {
            PhaseMeasure phase(hw, "PVhi");
            o_hi_writer.configure("O_hi_streaming_writeback", O_HI_FP32, 35 * 64 * 4);
            pv_hi_gemm.configure("PV_hi", 35, 64, 99, 0, 0, &o_hi_writer, ROW_MAJOR, nullptr, 64);
            scheduler.gemm = &pv_hi_gemm;
            scheduler.writer = &o_hi_writer;
            scheduler.quant = nullptr;
            scheduler.runUntil([&]() { return pv_hi_gemm.done && o_hi_writer.done; });
            phases.push_back(phase.finish());
        }

        q_quant.refreshExpected(q_gemm.output);
        k_quant.refreshExpected(k_gemm.output);
        v_quant.refreshExpected(v_gemm.output);
        q_quant.validateExpected();
        k_quant.validateExpected();
        v_quant.validateExpected();
        if (!softmax_rtl.done()) throw std::runtime_error("Softmax RTL did not emit all 100 Entries");

        const uint64_t core_cycles = hw.cycles - core_start;
        const uint64_t core_read_grants = hw.read_grants - core_read_grants_start;
        const uint64_t core_write_grants = hw.write_grants - core_write_grants_start;
        const uint64_t core_read_bytes = hw.read_bytes - core_read_bytes_start;
        const uint64_t core_write_bytes = hw.write_bytes - core_write_bytes_start;

        const uint64_t verification_start = hw.cycles;
        const std::vector<uint8_t> lo_readback = hw.genericRead(O_LO_FP32, 64 * 64 * 4);
        const std::vector<uint8_t> hi_readback = hw.genericRead(O_HI_FP32, 35 * 64 * 4);
        const bool lo_readback_ok = lo_readback == matrixBytes(pv_lo_gemm.output);
        const bool hi_readback_ok = hi_readback == matrixBytes(pv_hi_gemm.output);
        if (!lo_readback_ok || !hi_readback_ok) throw std::runtime_error("final output DMA readback mismatch");
        const uint64_t verification_cycles = hw.cycles - verification_start;

        Matrix o(99, 64);
        for (int r = 0; r < 64; ++r) for (int c = 0; c < 64; ++c) o.at(r, c) = pv_lo_gemm.output.at(r, c);
        for (int r = 0; r < 35; ++r) for (int c = 0; c < 64; ++c) o.at(r + 64, c) = pv_hi_gemm.output.at(r, c);
        const Matrix& s = qk_gemm.output;
        const Matrix p_matrix = softmax_rtl.decodeProbabilities();
        const PackedOperand& p_mx = softmax_rtl.result;
        softmax_rtl.dumpEntries("results/s4_p_entries.bin");
        {
            std::ofstream dump("results/s4_qk_fx16.bin", std::ios::binary);
            if (!dump) throw std::runtime_error("cannot create QK FX16 dump");
            for (float value : s.data) {
                const int16_t code = static_cast<int16_t>(std::lround(value * 256.0f));
                dump.write(reinterpret_cast<const char*>(&code), sizeof(code));
            }
        }

        const Matrix q_ref = gemmFloat(x, wq), k_ref = gemmFloat(x, wk), v_ref = gemmFloat(x, wv);
        Matrix s_ref = gemmFloat(q_ref, transpose(k_ref));
        for (size_t i = 0; i < s_ref.data.size(); ++i) s_ref.data[i] /= 8.0f;
        const Matrix p_ref = softmax(s_ref), o_ref = gemmFloat(p_ref, v_ref);
        const Matrix q_packed = gemmPackedReference(x_mx, wq_mx, 99, 64, 64);
        const Matrix k_packed = gemmPackedReference(x_mx, wk_mx, 99, 64, 64);
        const Matrix v_packed = gemmPackedReference(x_mx, wv_mx, 99, 64, 64);
        Matrix s_packed = gemmPackedReference(q_quant.result, k_quant.result, 99, 99, 64);
        for (size_t i = 0; i < s_packed.data.size(); ++i) s_packed.data[i] /= 8.0f;
        const Matrix o_packed = gemmPackedReference(p_mx, v_quant.result, 99, 64, 99);
        const ErrorMetrics q_error = compare(q_gemm.output, q_ref);
        const ErrorMetrics k_error = compare(k_gemm.output, k_ref);
        const ErrorMetrics v_error = compare(v_gemm.output, v_ref);
        const ErrorMetrics s_error = compare(s, s_ref), p_error = compare(p_matrix, p_ref), o_error = compare(o, o_ref);
        const ErrorMetrics q_rtl = compare(q_gemm.output, q_packed);
        const ErrorMetrics k_rtl = compare(k_gemm.output, k_packed);
        const ErrorMetrics v_rtl = compare(v_gemm.output, v_packed);
        const ErrorMetrics s_rtl = compare(s, s_packed), o_rtl = compare(o, o_packed);
        const ErrorMetrics gq = compare(q_ref, tensors.at("golden_Q"));
        const ErrorMetrics gk = compare(k_ref, tensors.at("golden_K"));
        const ErrorMetrics gv = compare(v_ref, tensors.at("golden_V"));
        const ErrorMetrics gs = compare(s_ref, tensors.at("golden_S"));
        const ErrorMetrics gp = compare(p_ref, tensors.at("golden_P"));
        const double golden_max = std::max(std::max(gq.max_abs, gk.max_abs),
            std::max(gv.max_abs, std::max(gs.max_abs, gp.max_abs)));
        const double max_rtl = std::max(std::max(q_rtl.relative_l2, k_rtl.relative_l2),
            std::max(v_rtl.relative_l2, std::max(s_rtl.relative_l2, o_rtl.relative_l2)));
        const uint64_t mxe_issue = q_gemm.stats.issue + k_gemm.stats.issue + v_gemm.stats.issue +
            qk_gemm.stats.issue + pv_lo_gemm.stats.issue + pv_hi_gemm.stats.issue;
        const double fp32_rtl_max = std::max(std::max(q_rtl.relative_l2, k_rtl.relative_l2),
            std::max(v_rtl.relative_l2, o_rtl.relative_l2));
        const bool pass = golden_max < 1.0e-4 && fp32_rtl_max < 1.0e-3 &&
            hw.real_quant_blocks == 652 && hw.quant_blocks == 656 &&
            hw.max_quant_outstanding == 2 && hw.adapter_buffer_fills == 4 &&
            hw.direct_quant_buffer_fills == 3 && lo_readback_ok && hi_readback_ok &&
            softmax_rtl.done() && softmax_rtl.bank0_entries == 100 && softmax_rtl.bank1_entries == 0 &&
            hw.p_sram_bytes == 0 && qk_gemm.softmax_credit_stalls == 0 &&
            softmax_rtl.maxGroupII() <= 50 &&
            softmax_rtl.p_lo_ready_cycle <= qk_gemm.end_cycle &&
            softmax_rtl.p_hi_ready_cycle <= pv_lo_gemm.end_cycle;

        std::ofstream json(output_path.c_str());
        json << std::setprecision(10) << "{\n  \"status\": \"" << (pass ? "PASS" : "FAIL") << "\",\n";
        json << "  \"model\": \"ATTENTION S4 cycle-accurate DMA/NICE/MXE/ACC65-FX16/Softmax-RTL subsystem\",\n";
        json << "  \"input\": \"" << input_path << "\",\n";
        json << "  \"offline_quantized_operands\": [\"X\",\"Wq\",\"Wk\",\"Wv\"],\n";
        json << "  \"softmax_rtl\": {\"entries\":" << softmax_rtl.entries
             << ",\"bank0_entries\":" << softmax_rtl.bank0_entries
             << ",\"bank1_entries\":" << softmax_rtl.bank1_entries
             << ",\"max_group_ii\":" << softmax_rtl.maxGroupII()
             << ",\"p_lo_ready_cycle\":" << softmax_rtl.p_lo_ready_cycle
             << ",\"p_hi_ready_cycle\":" << softmax_rtl.p_hi_ready_cycle
             << ",\"qk_end_cycle\":" << qk_gemm.end_cycle
             << ",\"pv_lo_end_cycle\":" << pv_lo_gemm.end_cycle
             << ",\"qk_credit_stalls\":" << qk_gemm.softmax_credit_stalls << "},\n";
        json << "  \"softmax_pipeline_event_counts\": [";
        for (int bit = 0; bit < 16; ++bit)
            json << (bit ? "," : "") << hw.softmax_pipeline_events[bit];
        json << "],\n";
        json << "  \"error_vs_float32\": {\n    \"Q\": " << jsonError(q_error) << ",\n    \"K\": " << jsonError(k_error)
             << ",\n    \"V\": " << jsonError(v_error) << ",\n    \"S\": " << jsonError(s_error)
             << ",\n    \"P\": " << jsonError(p_error) << ",\n    \"PV\": " << jsonError(o_error) << "\n  },\n";
        json << "  \"error_rtl_vs_packed_cpp\": {\n    \"Q\": " << jsonError(q_rtl) << ",\n    \"K\": " << jsonError(k_rtl)
             << ",\n    \"V\": " << jsonError(v_rtl) << ",\n    \"S\": " << jsonError(s_rtl)
             << ",\n    \"PV\": " << jsonError(o_rtl) << "\n  },\n";
        json << "  \"golden_tensor_max_abs\": " << golden_max << ",\n  \"phases\": [\n";
        for (size_t i = 0; i < phases.size(); ++i) {
            const Phase& p = phases[i];
            json << "    {\"name\":\"" << p.name << "\",\"start\":" << p.start << ",\"cycles\":" << p.cycles
                 << ",\"read_grants\":" << p.read_grants << ",\"write_grants\":" << p.write_grants
                 << ",\"read_bytes\":" << p.read_bytes << ",\"write_bytes\":" << p.write_bytes << "}"
                 << (i + 1 == phases.size() ? "\n" : ",\n");
        }
        json << "  ],\n  \"intervals\": [\n";
        for (size_t i = 0; i < intervals.size(); ++i) {
            const Interval& in = intervals[i];
            json << "    {\"name\":\"" << in.name << "\",\"kind\":\"" << in.kind << "\",\"start\":" << in.start
                 << ",\"end\":" << in.end << "}" << (i + 1 == intervals.size() ? "\n" : ",\n");
        }
        json << "  ],\n  \"gemm_cycles\": {\n"
             << "    \"Q\": [" << q_gemm.stats.issue << "," << q_gemm.stats.drain << "],\n"
             << "    \"K\": [" << k_gemm.stats.issue << "," << k_gemm.stats.drain << "],\n"
             << "    \"V\": [" << v_gemm.stats.issue << "," << v_gemm.stats.drain << "],\n"
             << "    \"QKt\": [" << qk_gemm.stats.issue << "," << qk_gemm.stats.drain << "],\n"
             << "    \"PV_lo\": [" << pv_lo_gemm.stats.issue << "," << pv_lo_gemm.stats.drain << "],\n"
             << "    \"PV_hi\": [" << pv_hi_gemm.stats.issue << "," << pv_hi_gemm.stats.drain << "]\n  },\n";
        json << "  \"summary\": {\n"
             << "    \"sram_preload_cycles\":" << preload_cycles << ",\n"
             << "    \"initial_operand_fill_cycles\":" << initial_fill_cycles << ",\n"
             << "    \"core_cycles\":" << core_cycles << ",\n"
             << "    \"core_time_us_at_150MHz\":" << core_cycles / 150.0 << ",\n"
             << "    \"verification_readback_cycles\":" << verification_cycles << ",\n"
             << "    \"mxe_issue_cycles\":" << mxe_issue << ",\n"
             << "    \"mxe_issue_utilization\":" << static_cast<double>(mxe_issue) / core_cycles << ",\n"
             << "    \"core_read_grant_cycles\":" << core_read_grants << ",\n"
             << "    \"core_write_grant_cycles\":" << core_write_grants << ",\n"
             << "    \"core_read_grant_utilization\":" << static_cast<double>(core_read_grants) / core_cycles << ",\n"
             << "    \"core_write_grant_utilization\":" << static_cast<double>(core_write_grants) / core_cycles << ",\n"
             << "    \"core_effective_read_bytes\":" << core_read_bytes << ",\n"
             << "    \"core_effective_write_bytes\":" << core_write_bytes << ",\n"
             << "    \"core_average_effective_read_bytes_per_cycle\":" << static_cast<double>(core_read_bytes) / core_cycles << ",\n"
             << "    \"core_average_effective_write_bytes_per_cycle\":" << static_cast<double>(core_write_bytes) / core_cycles << ",\n"
             << "    \"offline_operand_internal_quantizer_requests\":0,\n"
             << "    \"quantizer_real_blocks\":" << hw.real_quant_blocks << ",\n"
             << "    \"quantizer_padding_blocks\":" << hw.quant_blocks - hw.real_quant_blocks << ",\n"
             << "    \"quantizer_max_outstanding\":" << hw.max_quant_outstanding << ",\n"
             << "    \"generic_dma_descriptors_including_readback\":" << hw.generic_dmas << ",\n"
             << "    \"adapter_buffer_fills\":" << hw.adapter_buffer_fills << ",\n"
             << "    \"direct_quant_buffer_fills\":" << hw.direct_quant_buffer_fills << ",\n"
             << "    \"p_shared_sram_bytes\":" << hw.p_sram_bytes << ",\n"
             << "    \"softmax_entries\":" << softmax_rtl.entries << ",\n"
             << "    \"softmax_max_group_ii\":" << softmax_rtl.maxGroupII() << ",\n"
             << "    \"softmax_qk_credit_stalls\":" << qk_gemm.softmax_credit_stalls << ",\n"
             << "    \"p_lo_ready_before_qk_end\":" << (softmax_rtl.p_lo_ready_cycle <= qk_gemm.end_cycle) << ",\n"
             << "    \"p_hi_ready_before_pv_lo_end\":" << (softmax_rtl.p_hi_ready_cycle <= pv_lo_gemm.end_cycle) << ",\n"
             << "    \"r9_baseline_core_cycles\":8032,\n"
             << "    \"core_cycle_reduction_vs_r9\":" << static_cast<int64_t>(8032) - static_cast<int64_t>(core_cycles) << ",\n"
             << "    \"final_output_dma_readback_bit_exact\":true\n  }\n}\n";
        json.close();

        std::cout << std::fixed << std::setprecision(6);
        std::cout << "ATTENTION PV relative L2 vs FP32: " << o_error.relative_l2 << "\n";
        std::cout << "ATTENTION RTL vs packed C++ maximum relative L2: " << max_rtl << "\n";
        std::cout << "ATTENTION real/padding quantizer blocks: " << hw.real_quant_blocks << " / "
                  << hw.quant_blocks - hw.real_quant_blocks << "; max outstanding: " << hw.max_quant_outstanding << "\n";
        std::cout << "ATTENTION core cycles: " << core_cycles << " (" << core_cycles / 150.0 << " us @150MHz)\n";
        std::cout << "ATTENTION core effective read/write bytes: " << core_read_bytes << " / " << core_write_bytes << "\n";
        std::cout << "ATTENTION MXE issue / read / write utilization: " << 100.0 * mxe_issue / core_cycles << "% / "
                  << 100.0 * core_read_grants / core_cycles << "% / " << 100.0 * core_write_grants / core_cycles << "%\n";
        std::cout << "ATTENTION adapter fills / direct quant fills: " << hw.adapter_buffer_fills << " / "
                  << hw.direct_quant_buffer_fills << "\n";
        std::cout << "ATTENTION_VALIDATION_" << (pass ? "PASS" : "FAIL") << "\nReport: " << output_path << "\n";
        return pass ? 0 : 2;
    } catch (const std::exception& error) {
        std::cerr << "ATTENTION_MODEL_ERROR: " << error.what() << "\n";
        return 1;
    }
}
