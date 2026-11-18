#pragma once
// Export-only path: reuse the proven offline operand quantization, then write
// the exact 2x2 shared-SRAM descriptor image consumed by the task sequencer.
#include <array>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <stdexcept>
#include <string>
#include <vector>

namespace e203_export {
using Descriptor = std::array<uint32_t, 32>;
constexpr uint32_t DESCRIPTOR_BASE = 0x00001000u;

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
constexpr uint32_t GEMM_USE_N6 = 1u << 27;
constexpr uint32_t WAIT_P_LO = 1u << 28;
constexpr uint32_t FFN_ACC_DIRECT = 1u << 29;

inline Descriptor make(uint32_t control, uint32_t id) {
    Descriptor d{};
    d[0] = control;
    d[31] = id;
    return d;
}
inline void gemm(Descriptor& d, uint16_t m, uint16_t n, uint16_t k,
                 uint16_t act_entry = 0, uint16_t row_group = 0,
                 uint16_t col_tile = 0) {
    d[1] = m | (static_cast<uint32_t>(n) << 16);
    d[2] = k | (static_cast<uint32_t>(act_entry) << 16);
    d[3] = (d[3] & 0xffff0000u) | row_group;
    d[22] = col_tile;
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
                 uint8_t row_group, uint8_t entry, uint8_t count,
                 uint8_t col_tiles, uint16_t sram_entry) {
    d[18] = bias; d[19] = spill; d[20] = g_sram;
    d[21] = row_group | (static_cast<uint32_t>(entry) << 8) |
            (static_cast<uint32_t>(count) << 16);
    d[23] = col_tiles | (static_cast<uint32_t>(sram_entry) << 16);
}

inline std::vector<Descriptor> descriptors() {
    constexpr int row_offsets[7] = {0, 16, 32, 48, 64, 80, 96};
    constexpr int row_counts[7] = {16, 16, 16, 16, 16, 16, 3};
    std::vector<Descriptor> image;
    auto add = [&](uint32_t control) {
        image.push_back(make(control, static_cast<uint32_t>(image.size())));
        return static_cast<int>(image.size()) - 1;
    };

    // Fill the inactive ping-pong bank.  The GEMM read bank must never equal
    // the DMA destination bank; both adapters reject that ownership violation.
    int s = add(WEIGHT_FILL_EN | ACT_FILL_EN | SET_BANKS |
                GEMM_ACT_BANK | GEMM_WEIGHT_BANK);
    weightFill(image[s], 0x10000, 128, 0, 0);
    activationFill(image[s], 0x09000, 200, 0, 0);

    s = add(GEMM_EN | WRITER_EN | WEIGHT_FILL_EN | SET_BANKS);
    gemm(image[s], 99, 64, 64); writer(image[s], 0x20000, 99 * 64 * 4);
    weightFill(image[s], 0x14000, 128, 0, 1);

    s = add(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | WEIGHT_FILL_EN |
            QUANT_WAIT_WRITER | SET_BANKS | GEMM_WEIGHT_BANK | QUANT_DST_BANK);
    gemm(image[s], 99, 64, 64); writer(image[s], 0x28000, 99 * 64 * 4);
    quant(image[s], 0x20000, 99, 2, 0x10000000);
    weightFill(image[s], 0x18000, 128, 0, 0);

    s = add(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | QUANT_WAIT_WRITER |
            QUANT_DST_WEIGHT | QUANT_DST_BANK | V_LAYOUT | SET_BANKS);
    gemm(image[s], 99, 64, 64); writer(image[s], 0x30000, 4 * 64 * 128);
    quant(image[s], 0x28000, 99, 2, 0x10010000);

    s = add(GEMM_EN | QUANT_EN | QUANT_WAIT | SOFTMAX_EN | WAIT_P_LO |
            QUANT_WAIT_WRITER | QUANT_WEIGHT | QUANT_DST_WEIGHT |
            SET_BANKS | GEMM_ACT_BANK | GEMM_WEIGHT_BANK | FX16);
    gemm(image[s], 64, 99, 64);
    quant(image[s], 0x30000, 64, 4, 0x10020000);

    s = add(GEMM_EN | WRITER_EN | SET_BANKS);
    gemm(image[s], 64, 64, 99); writer(image[s], 0x46000, 64 * 64 * 4);

    s = add(GEMM_EN | SOFTMAX_EN | WAIT_SOFTMAX_DONE | SET_BANKS |
            GEMM_ACT_BANK | GEMM_WEIGHT_BANK | FX16);
    gemm(image[s], 35, 99, 64, 64, 32);

    // A_lo was fully written by the preceding PV_lo descriptor.  Do not
    // couple its 64-row quantizer to this descriptor's 35-row PV_hi writer.
    s = add(GEMM_EN | WRITER_EN | QUANT_EN | QUANT_WAIT | WAIT_P_HI |
            QUANT_DST_BANK | WEIGHT_FILL_EN | SET_BANKS);
    gemm(image[s], 35, 64, 99, 0, 32); writer(image[s], 0x4a000, 35 * 64 * 4);
    quant(image[s], 0x46000, 64, 2, 0x10030000);
    weightFill(image[s], 0x1c000, 128, 0, 1);

    s = add(GEMM_EN | QUANT_EN | QUANT_WAIT | QUANT_WAIT_WRITER | N6_START |
            N6_ENTRY_TO_SRAM | SET_BANKS | GEMM_ACT_BANK | GEMM_WEIGHT_BANK |
            GEMM_USE_N6 | FX16);
    gemm(image[s], 64, 64, 64);
    quant(image[s], 0x4a000, 35, 2, 0x10040000);
    n6(image[s], 0x7d000, 0x61000, 0x64200, 0x20000);

    s = add(GEMM_EN | N6_WAIT | N6_ENTRY_TO_SRAM | SET_BANKS |
            GEMM_WEIGHT_BANK | GEMM_USE_N6 | FX16);
    gemm(image[s], 35, 64, 64, 0, 32);

    s = add(WEIGHT_FILL_EN | ACT_FILL_EN | SET_BANKS |
            GEMM_ACT_BANK | GEMM_WEIGHT_BANK);
    activationFill(image[s], 0x20000, 200, 0, 0);
    weightFill(image[s], 0x6c000, 256, 0, 0);

    for (int column_half = 0; column_half < 2; ++column_half) {
        for (int block = 0; block < 7; ++block) {
            const int rows = row_counts[block], row_offset = row_offsets[block];
            uint32_t control = GEMM_EN | FFN1_START | FFN_G_SRAM_MODE | FFN_ACC_DIRECT | FX16 | SET_BANKS;
            if (column_half) control |= GEMM_WEIGHT_BANK;
            if (column_half == 0 && block == 0) control |= WEIGHT_FILL_EN;
            s = add(control);
            gemm(image[s], rows, 128, 64, row_offset, row_offset / 2);
            if (column_half == 0 && block == 0)
                weightFill(image[s], 0x6c000 + 256 * 128, 256, 0, 1);
            ffn1(image[s], 0x7c000 + column_half * 256, 0x20000, 0x38000,
                 row_offset / 2, 0, ((rows + 1) / 2) * 4, 64, column_half * 4);
        }
    }

    s = add(ACT_FILL_EN | WEIGHT_FILL_EN | N6_START | N6_ENTRY_TO_SRAM | SET_BANKS |
            GEMM_ACT_BANK | GEMM_WEIGHT_BANK);
    activationFill(image[s], 0x38000, 128, 0, 0);
    weightFill(image[s], 0x51000, 256, 0, 0);
    n6(image[s], 0x7d400, 0x64200, 0x67400, 0x20000);

    s = add(WEIGHT_FILL_EN | SET_BANKS);
    weightFill(image[s], 0x51000 + 256 * 128, 256, 0, 1);

    for (int block = 0; block < 7; ++block) {
        const int rows = row_counts[block], row_offset = row_offsets[block];
        const int groups = (rows + 1) / 2;
        if (block != 0) {
            s = add(ACT_FILL_EN | SET_BANKS | GEMM_ACT_BANK);
            activationFill(image[s], 0x38000 + (row_offset / 2) * 8 * 256,
                           groups * 16, 0, 0);
        }
        for (int group = 0; group < groups; ++group) {
            const int group_rows = (rows - group * 2) < 2 ? (rows - group * 2) : 2;
            for (int column_half = 0; column_half < 2; ++column_half) {
                const bool last = block == 6 && group == groups - 1 && column_half == 1;
                uint32_t control = GEMM_EN | GEMM_USE_N6 | N6_ENTRY_TO_SRAM |
                                   FX16 | SET_BANKS;
                if (column_half) control |= GEMM_WEIGHT_BANK;
                if (last) control |= N6_WAIT | DESC_LAST;
                s = add(control);
                gemm(image[s], group_rows, 32, 256, group * 8,
                     row_offset / 2 + group, column_half * 16);
            }
        }
    }
    if (image.size() != 133 || (image.back()[0] & DESC_LAST) == 0)
        throw std::runtime_error("unexpected 2x2 descriptor schedule length");
    if (DESCRIPTOR_BASE + image.size() * 128 > 0x8000)
        throw std::runtime_error("descriptor image overlaps shared-SRAM data");
    return image;
}

inline void exportImage(Hardware& hw, const std::string& directory) {
    const auto image = descriptors();
    for (size_t stage = 0; stage < image.size(); ++stage) {
        for (size_t beat = 0; beat < 4; ++beat) {
            std::array<uint32_t, 8> words{};
            for (size_t lane = 0; lane < 8; ++lane) words[lane] = image[stage][beat * 8 + lane];
            hw.initWrite(DESCRIPTOR_BASE + stage * 128 + beat * 32, words);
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
