#ifndef ATTENTION_REFERENCE_HPP
#define ATTENTION_REFERENCE_HPP

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

namespace attention_ref {

const int BLOCK_SIZE = 32;

inline uint32_t floatBits(float value) {
    uint32_t bits;
    std::memcpy(&bits, &value, sizeof(bits));
    return bits;
}

inline float bitsFloat(uint32_t bits) {
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

inline int clz23(uint32_t value) {
    value &= 0x7FFFFFu;
    for (int i = 0; i < 23; ++i) if (value & (1u << (22 - i))) return i;
    return 23;
}

inline uint8_t scaleFromAbsmax(float absmax) {
    const uint32_t bits = floatBits(absmax);
    const uint32_t exp = (bits >> 23) & 0xFFu;
    const uint32_t mant = bits & 0x7FFFFFu;
    if (exp == 0xFFu) return mant == 0 ? 254 : 0;
    if (exp == 0) return 0;
    int scale = static_cast<int>(exp) - 8 + (mant > 0x600000u ? 1 : 0);
    scale = std::max(0, std::min(254, scale));
    return static_cast<uint8_t>(scale);
}

inline uint8_t encodeE4M3(float value, uint8_t scale) {
    const uint32_t bits = floatBits(value);
    const uint32_t sign = bits & 0x80000000u;
    const uint32_t exp = (bits >> 23) & 0xFFu;
    const uint32_t mant = bits & 0x7FFFFFu;
    const uint8_t sign8 = sign ? 0x80 : 0x00;
    if (exp == 0xFFu) return mant ? 0x00 : static_cast<uint8_t>(sign8 | 0x7Eu);
    if (exp == 0 && mant == 0) return sign8;
    uint32_t sig;
    int e2;
    if (exp != 0) {
        sig = 0x800000u | mant;
        e2 = static_cast<int>(exp) - static_cast<int>(scale);
    } else {
        const int lz = clz23(mant);
        sig = (mant << (lz + 1)) & 0xFFFFFFu;
        e2 = -lz - static_cast<int>(scale);
    }
    if (e2 > 8) return static_cast<uint8_t>(sign8 | 0x7Eu);
    if (e2 >= -6) {
        const uint32_t kept = (sig >> 20) & 0x7u;
        const bool rbit = ((sig >> 19) & 1u) != 0;
        const bool sticky = (sig & 0x7FFFFu) != 0;
        uint32_t m3 = kept + ((rbit && (sticky || (kept & 1u))) ? 1u : 0u);
        int e2n = e2;
        if (m3 == 8) { m3 = 0; ++e2n; }
        if (e2n > 8 || (e2n == 8 && m3 > 6)) return static_cast<uint8_t>(sign8 | 0x7Eu);
        return static_cast<uint8_t>(sign8 | (((e2n + 7) & 0xF) << 3) | (m3 & 0x7u));
    }
    if (e2 >= -10) {
        const int shift = 14 - e2;
        uint32_t q = sig >> shift;
        const uint32_t mask = (1u << shift) - 1u;
        const uint32_t rem = sig & mask;
        const uint32_t half = 1u << (shift - 1);
        if (rem > half || (rem == half && (q & 1u))) ++q;
        return static_cast<uint8_t>(sign8 | (q & 0xFu));
    }
    return sign8;
}

inline float decodeE4M3(uint8_t code, uint8_t scale) {
    const bool sign = (code & 0x80u) != 0;
    const int exp = (code >> 3) & 0xF;
    const int mant = code & 7;
    float value;
    if (exp == 0) value = std::ldexp(static_cast<float>(mant) / 8.0f, -6);
    else if (exp == 15 && mant == 7) value = 0.0f;
    else value = std::ldexp(1.0f + static_cast<float>(mant) / 8.0f, exp - 7);
    value = std::ldexp(value, static_cast<int>(scale) - 127);
    return sign ? -value : value;
}

struct Matrix {
    int rows = 0, cols = 0;
    std::vector<float> data;
    Matrix() {}
    Matrix(int r, int c) : rows(r), cols(c), data(static_cast<size_t>(r) * c, 0.0f) {}
    float& at(int r, int c) { return data[static_cast<size_t>(r) * cols + c]; }
    float at(int r, int c) const { return data[static_cast<size_t>(r) * cols + c]; }
};

struct Block {
    std::array<uint8_t, BLOCK_SIZE> codes{};
    uint8_t scale = 0;
    bool operator==(const Block& other) const { return codes == other.codes && scale == other.scale; }
};

struct PackedOperand {
    int lines = 0, k = 0, kblocks = 0;
    uint32_t base = 0;
    size_t fill_block_count = 0;
    std::vector<Block> blocks;
    const Block& at(int line, int kb) const {
        static const Block zero;
        if (line < 0 || line >= lines || kb < 0 || kb >= kblocks) return zero;
        return blocks[static_cast<size_t>(line) * kblocks + kb];
    }
};

inline Block quantizeBlockReference(const std::array<float, BLOCK_SIZE>& values) {
    Block result;
    float absmax = 0.0f;
    for (int i = 0; i < BLOCK_SIZE; ++i)
        if (!std::isnan(values[i])) absmax = std::max(absmax, std::fabs(values[i]));
    result.scale = scaleFromAbsmax(absmax);
    for (int i = 0; i < BLOCK_SIZE; ++i) result.codes[i] = encodeE4M3(values[i], result.scale);
    return result;
}

inline float decodeAt(const PackedOperand& operand, int line, int k) {
    const Block& block = operand.at(line, k / BLOCK_SIZE);
    return decodeE4M3(block.codes[k % BLOCK_SIZE], block.scale);
}

inline Matrix gemmFloat(const Matrix& a, const Matrix& b) {
    if (a.cols != b.rows) throw std::runtime_error("FP32 GEMM dimension mismatch");
    Matrix out(a.rows, b.cols);
    for (int m = 0; m < a.rows; ++m) for (int n = 0; n < b.cols; ++n) {
        double sum = 0.0;
        for (int k = 0; k < a.cols; ++k)
            sum += static_cast<double>(a.at(m, k)) * b.at(k, n);
        out.at(m, n) = static_cast<float>(sum);
    }
    return out;
}

inline Matrix gemmPackedReference(const PackedOperand& a, const PackedOperand& w, int m, int n, int k) {
    Matrix out(m, n);
    for (int row = 0; row < m; ++row) for (int col = 0; col < n; ++col) {
        double sum = 0.0;
        for (int kk = 0; kk < k; ++kk)
            sum += static_cast<double>(decodeAt(a, row, kk)) * decodeAt(w, col, kk);
        out.at(row, col) = static_cast<float>(sum);
    }
    return out;
}

inline Matrix transpose(const Matrix& input) {
    Matrix out(input.cols, input.rows);
    for (int r = 0; r < input.rows; ++r) for (int c = 0; c < input.cols; ++c) out.at(c, r) = input.at(r, c);
    return out;
}

inline Matrix softmax(const Matrix& input) {
    Matrix out(input.rows, input.cols);
    for (int r = 0; r < input.rows; ++r) {
        double maximum = -std::numeric_limits<double>::infinity();
        for (int c = 0; c < input.cols; ++c) maximum = std::max(maximum, static_cast<double>(input.at(r, c)));
        double sum = 0.0;
        for (int c = 0; c < input.cols; ++c) {
            const double value = std::exp(static_cast<double>(input.at(r, c)) - maximum);
            out.at(r, c) = static_cast<float>(value);
            sum += value;
        }
        for (int c = 0; c < input.cols; ++c) out.at(r, c) = static_cast<float>(out.at(r, c) / sum);
    }
    return out;
}

struct ErrorMetrics { double max_abs = 0.0, rmse = 0.0, relative_l2 = 0.0; };

inline ErrorMetrics compare(const Matrix& actual, const Matrix& expected) {
    if (actual.rows != expected.rows || actual.cols != expected.cols)
        throw std::runtime_error("matrix comparison shape mismatch");
    ErrorMetrics result;
    double square_error = 0.0, square_reference = 0.0;
    for (size_t i = 0; i < actual.data.size(); ++i) {
        const double a = actual.data[i], e = expected.data[i];
        if (!std::isfinite(a)) throw std::runtime_error("non-finite RTL result");
        result.max_abs = std::max(result.max_abs, std::fabs(a - e));
        square_error += (a - e) * (a - e);
        square_reference += e * e;
    }
    result.rmse = std::sqrt(square_error / actual.data.size());
    result.relative_l2 = std::sqrt(square_error / std::max(square_reference, 1.0e-30));
    return result;
}

inline std::map<std::string, Matrix> loadInputs(const std::string& path) {
    std::ifstream input(path.c_str(), std::ios::binary);
    if (!input) throw std::runtime_error("cannot open input: " + path);
    uint32_t header[5];
    input.read(reinterpret_cast<char*>(header), sizeof(header));
    if (!input || header[0] != 0x4B575431u || header[1] != 1 || header[2] != 99 || header[3] != 64)
        throw std::runtime_error("invalid KWT-1 input header");
    std::map<std::string, Matrix> tensors;
    for (uint32_t index = 0; index < header[4]; ++index) {
        char name_raw[32];
        uint32_t shape[2];
        input.read(name_raw, sizeof(name_raw));
        input.read(reinterpret_cast<char*>(shape), sizeof(shape));
        Matrix matrix(shape[0], shape[1]);
        input.read(reinterpret_cast<char*>(matrix.data.data()), matrix.data.size() * sizeof(float));
        if (!input) throw std::runtime_error("truncated tensor input");
        tensors[std::string(name_raw, strnlen(name_raw, sizeof(name_raw)))] = matrix;
    }
    return tensors;
}

} // namespace attention_ref
#endif
