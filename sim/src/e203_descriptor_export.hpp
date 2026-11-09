#pragma once
// Export-only path: reuses the proven offline operand quantization, then writes
// the exact shared-SRAM descriptor image consumed by encoder_task_sequencer.
#include <array>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <stdexcept>
#include <string>

namespace e203_export {
using Descriptor = std::array<uint32_t, 32>;

constexpr uint32_t GEMM_EN = 1u << 0;
constexpr uint32_t WRITER_EN = 1u << 1;
constexpr uint32_t QUANT_EN = 1u << 2;
constexpr uint32_t QUANT_WAIT = 1u << 3;
constexpr uint32_t WEIGHT_FILL_EN = 1u << 4;
constexpr uint32_t ACT_FILL_EN = 1u << 5;
constexpr uint32_t N6_START = 1u << 6;
constexpr uint32_t N6_WAIT = 1u << 7;
constexpr uint32_t FFN1_START = 1u << 8;
constexpr uint32_t SOFTMAX_EN = 1u << 9;
constexpr uint32_t WAIT_SOFTMAX_DONE = 1u << 10;
constexpr uint32_t WAIT_P_HI = 1u << 11;
constexpr uint32_t DESC_LAST = 1u << 12;
constexpr uint32_t SET_BANKS = 1u << 13;
constexpr uint32_t QUANT_WEIGHT = 1u << 14;
constexpr uint32_t QUANT_DST_WEIGHT = 1u << 15;
constexpr uint32_t QUANT_DST_BANK = 1u << 16;
constexpr uint32_t QUANT_WAIT_WRITER = 1u << 17;
constexpr uint32_t N6_ENTRY_TO_SRAM = 1u << 18;
constexpr uint32_t FFN_G_SRAM_MODE = 1u << 20;
constexpr uint32_t FFN_DST_BANK = 1u << 21;
constexpr uint32_t FFN_FILL_ENABLE = 1u << 22;
constexpr uint32_t FX16 = 1u << 23;
constexpr uint32_t V_LAYOUT = 1u << 24;
constexpr uint32_t GEMM_ACT_BANK = 1u << 25;
constexpr uint32_t GEMM_WEIGHT_BANK = 1u << 26;

inline Descriptor make(uint32_t control, uint32_t id) {
    Descriptor d{};
    d[0] = control;
    d[31] = id;
    return d;
}
inline void gemm(Descriptor& d, uint16_t m, uint16_t n, uint16_t k,
                 uint16_t act_entry = 0, uint16_t row_group = 0) {
    d[1] = m | (static_cast<uint32_t>(n) << 16);
    d[2] = k | (static_cast<uint32_t>(act_entry) << 16);
    d[3] = (d[3] & 0xffff0000u) | row_group;
}
inline void writer(Descriptor& d, uint32_t base, uint32_t bytes) {
    d[4] = base; d[5] = bytes;
}
inline void quant(Descriptor& d, uint32_t source, uint16_t rows, uint16_t kblocks,
                  uint32_t virtual_base, uint16_t dst_entry = 0) {
    d[3] = (d[3] & 0x0000ffffu) | (static_cast<uint32_t>(dst_entry) << 16);
    d[6] = source;
    d[7] = rows | (static_cast<uint32_t>(kblocks) << 16);
    d[8] = 0;
    d[9] = virtual_base;
}
inline void weightFill(Descriptor& d, uint32_t source, uint16_t blocks,
                       uint16_t entry, bool bank) {
    d[10] = source;
    d[11] = blocks | (static_cast<uint32_t>(entry) << 16) |
            (static_cast<uint32_t>(bank) << 24);
}
inline void activationFill(Descriptor& d, uint32_t source, uint16_t blocks,
                           uint16_t entry, bool bank) {
    d[12] = source;
    d[13] = blocks | (static_cast<uint32_t>(entry) << 16) |
            (static_cast<uint32_t>(bank) << 24);
}
inline void n6(Descriptor& d, uint32_t params, uint32_t x, uint32_t y, uint32_t entry) {
    d[14] = params; d[15] = x; d[16] = y; d[17] = entry;
}
inline void ffn1(Descriptor& d, uint32_t bias, uint32_t spill, uint32_t g_sram,
                 uint8_t row_group, uint8_t entry, uint8_t count) {
    d[18] = bias; d[19] = spill; d[20] = g_sram;
    d[21] = row_group | (static_cast<uint32_t>(entry) << 8) |
            (static_cast<uint32_t>(count) << 16);
}

inline std::array<Descriptor, 16> descriptors() {
    std::array<Descriptor, 16> d{};
    d[0] = make(WEIGHT_FILL_EN | ACT_FILL_EN | SET_BANKS |
                GEMM_ACT_BANK | GEMM_WEIGHT_BANK, 0);
    weightFill(d[0], 0x10000, 128, 0, 0);
    activationFill(d[0], 0x09000, 200, 0, 0);

    d[1] = make(GEMM_EN | WRITER_EN | WEIGHT_FILL_EN | SET_BANKS, 1);
    gemm(d[1], 99, 64, 64); writer(d[1], 0x20000, 99 * 64 * 4);
    weightFill(d[1], 0x14000, 128, 0, 1);

    d[2] = make(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | WEIGHT_FILL_EN |
                QUANT_WAIT_WRITER | GEMM_WEIGHT_BANK | QUANT_DST_BANK, 2);
    gemm(d[2], 99, 64, 64); writer(d[2], 0x28000, 99 * 64 * 4);
    quant(d[2], 0x20000, 99, 2, 0x10000000);
    weightFill(d[2], 0x18000, 128, 0, 0);

    d[3] = make(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | QUANT_WAIT_WRITER |
                QUANT_DST_WEIGHT | QUANT_DST_BANK | V_LAYOUT, 3);
    gemm(d[3], 99, 64, 64); writer(d[3], 0x30000, 4 * 64 * 128);
    quant(d[3], 0x28000, 99, 2, 0x10010000);

    d[4] = make(GEMM_EN | QUANT_EN | QUANT_WAIT | SOFTMAX_EN | WAIT_SOFTMAX_DONE |
                QUANT_WAIT_WRITER | QUANT_WEIGHT | QUANT_DST_WEIGHT |
                GEMM_ACT_BANK | GEMM_WEIGHT_BANK | FX16, 4);
    gemm(d[4], 99, 99, 64);
    quant(d[4], 0x30000, 64, 4, 0x10020000);

    d[5] = make(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | WAIT_P_HI |
                QUANT_WAIT_WRITER | QUANT_DST_BANK, 5);
    gemm(d[5], 64, 64, 99); writer(d[5], 0x46000, 64 * 64 * 4);
    quant(d[5], 0x46000, 64, 2, 0x10030000);

    d[6] = make(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT_WRITER | QUANT_DST_BANK, 6);
    gemm(d[6], 35, 64, 99, 64, 0);
    writer(d[6], 0x4a000, 35 * 64 * 4);
    quant(d[6], 0x4a000, 35, 2, 0x10040000, 32);

    d[7] = make(QUANT_WAIT | WEIGHT_FILL_EN | SET_BANKS | GEMM_WEIGHT_BANK, 7);
    weightFill(d[7], 0x1c000, 128, 0, 0);

    d[8] = make(GEMM_EN | N6_START | N6_WAIT | GEMM_ACT_BANK | FX16, 8);
    gemm(d[8], 99, 64, 64);
    n6(d[8], 0x60000, 0x61000, 0x64200, 0);

    d[9] = make(WEIGHT_FILL_EN | SET_BANKS | GEMM_WEIGHT_BANK, 9);
    weightFill(d[9], 0x6c000, 512, 0, 0);

    d[10] = make(GEMM_EN | WEIGHT_FILL_EN | FFN1_START | FFN_DST_BANK |
                 FFN_FILL_ENABLE | FX16, 10);
    gemm(d[10], 32, 256, 64);
    weightFill(d[10], 0x6c020, 512, 0, 1);
    ffn1(d[10], 0x7c000, 0x4d000, 0x55000, 0, 0, 64);

    d[11] = make(GEMM_EN | FFN1_START | FFN_DST_BANK | FFN_FILL_ENABLE | FX16, 11);
    gemm(d[11], 32, 256, 64, 16, 8);
    ffn1(d[11], 0x7c000, 0x4d000, 0x55000, 8, 64, 64);

    d[12] = make(GEMM_EN | FFN1_START | FFN_G_SRAM_MODE | FX16, 12);
    gemm(d[12], 35, 256, 64, 32, 16);
    ffn1(d[12], 0x7c000, 0x4d000, 0x55000, 16, 0, 72);

    d[13] = make(ACT_FILL_EN | SET_BANKS | GEMM_ACT_BANK, 13);
    activationFill(d[13], 0x55000, 288, 0, 0);

    d[14] = make(GEMM_EN | N6_START | N6_ENTRY_TO_SRAM | GEMM_ACT_BANK |
                 GEMM_WEIGHT_BANK | FX16, 14);
    gemm(d[14], 64, 64, 256);
    n6(d[14], 0x60400, 0x64200, 0x67400, 0x7c400);

    d[15] = make(GEMM_EN | N6_WAIT | N6_ENTRY_TO_SRAM | DESC_LAST |
                 GEMM_WEIGHT_BANK | FX16, 15);
    gemm(d[15], 35, 64, 256, 0, 16);
    n6(d[15], 0x60400, 0x64200, 0x67400, 0x7c400);
    return d;
}

inline void exportImage(Hardware& hw, const std::string& directory) {
    const auto image = descriptors();
    for (size_t stage = 0; stage < image.size(); ++stage) {
        for (size_t beat = 0; beat < 4; ++beat) {
            std::array<uint32_t, 8> words{};
            for (size_t lane = 0; lane < 8; ++lane) words[lane] = image[stage][beat * 8 + lane];
            hw.initWrite(0x7f800u + stage * 128 + beat * 32, words);
        }
    }
#ifdef E203_PRELOAD_EXPORT
    std::ofstream out(directory + "/e203_sram_preload.hex");
    out << std::hex << std::setfill('0');
    for (const auto& record : hw.e203_init_records) {
        out << std::setw(8) << record.addr << ' ' << std::setw(8) << record.strb;
        for (uint32_t word : record.words) out << ' ' << std::setw(8) << word;
        out << '\n';
    }
    if (!out) throw std::runtime_error("failed to export E203 SRAM preload");
    std::ofstream desc_out(directory + "/e203_descriptors.hex");
    desc_out << std::hex << std::setfill('0');
    for (const auto& descriptor : image)
        for (uint32_t word : descriptor) desc_out << std::setw(8) << word << '\n';
    if (!desc_out) throw std::runtime_error("failed to export E203 descriptors");
#endif
}
} // namespace e203_export
