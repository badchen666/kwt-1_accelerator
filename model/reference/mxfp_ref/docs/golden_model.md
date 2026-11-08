# Python Golden Model 设计

## 目的

cocotb 回归需要一个**位精确的 golden**，对每一笔 `mxfp8_block_acc` 输入都能算出 RTL 应该输出的 32-bit FP32 模式。同时还需要一个**高精度参考**，用来在精度章节里量"RTL 与无限精度运算的最大相对误差"（赛题第 III 条 / DeepSeek-V3 §3.3.2）。

这两件事在同一个 Python 包里实现，但接口分开。

## 与 C++ 参考的关系

`model/cpp/mxfp8_block_acc_ref.cpp` 已经把核心常量与一条 block 通路写出来了，Python 实现以它为蓝本，但**修正两处与 RTL 不一致的地方**：

| 项 | RTL 实际行为 (`rtl/`) | C++ ref 现状 | Python golden 取值 |
|---|---|---|---|
| subnormal 时的 `exp_calc` | `mxfp8_decode.v:25` 输出 `4'b1` | `mxfp8_block_acc_ref.cpp:58` 直接 `r.exp_calc = exp;`（=0） | **跟 RTL，subnormal → 1** |
| 尾数对齐右移 | `mxfp8_block_acc.v` 的 `rshift_jam_16`：低 `shamt` 位 OR 进 LSB（pure sticky / jam） | `mxfp8_block_acc_ref.cpp:163` `(extend_mant + (1<<(shamt-1))) >> shamt`（round-half-up） | **跟 RTL，jam 风格** |

C++ 文件的算式之所以"歪了一点"还能输出像样的数，是因为它选的样例 (`0x03 * 0x02`) 在 jam vs round-half-up 下结果碰巧一致，且 subnormal 的 exp_calc 偏差被 `EXP_OFFSET` 抵消了。对一般随机 stimulus，两套实现会在 LSB 上分叉。Python golden 必须照 RTL 走，否则 scoreboard 会假报错。

赛题精度评估那一条另算：那时用 Python `Fraction` 做无误差累加，再和 RTL 的 FP32 输出比，这才是赛题要求的"相对误差"。

## 常量

跟 `model/cpp/mxfp8_block_acc_ref.cpp:13` 一致：

```text
BLOCK_SIZE  = 32
GUARD_BITS  = 8
MANT_EXT_W  = 16          # 8 + GUARD_BITS
SIGNED_W    = 17
ACC_SUM_W   = 22          # 单 block 内部累加宽度（block-only golden）
EXP_OFFSET  = 282         # (3+7)*2 + 127*2 + 8
COMMON_EXP  = -32         # stream-acc 路径的对齐基准，对应 STREAM_COMMON_EXP
STREAM_ACC_W = 64         # stream-acc 累加器宽度
```

E4M3 / E8M0 编码沿用 OCP MX v1.0 §6.1 与 §5.4：

- E4M3：`{sign[1], exp[4], mant[3]}`，bias=7，subnormal 时 `value = mant/8 · 2^(1-7)`，`is_nan = (exp==0xF & mant==0x7)`，无 inf。
- E8M0：纯 8-bit 指数，bias=127，唯一的 NaN encoding 是 `0xFF`。

## 包结构

新代码全部放在 `model/python/mxfp8/`（实现阶段再建，本期只规划）：

```text
model/python/
  __init__.py
  mxfp8/
    __init__.py       # 暴露 decode/mul/block/pack/Reference/HighPrecRef
    consts.py         # 上节列出的常量
    decode.py         # E4M3 / E8M0 编码-解码
    mul.py            # 与 rtl/mxfp8_mul.v 一一对应
    align.py          # rshift_jam_16 的 Python 等价；以及 round-half-up，供精度对比
    pack.py           # FP32 RNE 打包，对应 rtl/mxfp8_fp32_pack.v
    block.py          # 单 block 通路：BlockAccRef.run(a, sa, b, sb) -> BlockAccResult
    stream.py         # 流式累加：StreamAccRef，对应 csa5_3_stream_acc + valid/last/nan 粘滞
    highprec.py       # 用 fractions.Fraction 做无误差累加，给精度章节用
    fp8_table.py      # 用于调试：256 个 E4M3 字节 -> Python float 的查找表
tests/
  test_decode_roundtrip.py
  test_mul_vs_table.py
  test_block_against_cpp.py    # 用 model/cpp/ 编出的二进制做交叉验证（exp_calc 那处差异要在驱动里对齐）
```

`tests/` 是 pytest 单测，**不依赖 RTL/cocotb**，先把 golden 自身锁死。cocotb 测试在 `tb/cocotb/<module>/` 下，import `model.python.mxfp8` 来当 scoreboard。

## 关键接口（草案）

```python
# decode.py
class DecodedFp8:
    sign: int          # 0/1
    exp_calc: int      # 4-bit，subnormal -> 1，与 RTL 对齐
    mant_calc: int     # 4-bit，{1,mant3} 或 {0,mant3}
    is_nan: bool
    is_zero: bool

def decode_e4m3(byte: int) -> DecodedFp8: ...
def decode_e8m0(byte: int) -> "E8m0":      # NaN / 指数值
    ...

# mul.py
class MulProd:
    sign: int
    exp: int           # 5-bit
    mant: int          # 8-bit
    is_nan: bool
    is_zero: bool

def mul_pair(a: DecodedFp8, b: DecodedFp8) -> MulProd: ...

# align.py
def rshift_jam_16(value: int, shamt: int) -> int:
    """与 rtl/mxfp8_block_acc.v 中 rshift_jam_16 完全等价的 16-bit 实现。"""

# block.py
@dataclass
class BlockAccResult:
    acc_sum: int          # 22-bit signed (单 block 路径) 或 64-bit signed (stream 路径)
    acc_sum_exp: int      # COMMON_EXP 对齐后的指数
    has_nan: bool
    overflow: bool
    fp32_bits: int        # 32-bit 模式

def run_block(a_bytes: list[int], scale_a: int,
              b_bytes: list[int], scale_b: int,
              *, mode: Literal["block", "stream"] = "stream") -> BlockAccResult: ...

# stream.py
class StreamAccRef:
    """对应 USE_ACC 路径：流式喂 block，遇 last_in 出 FP32。"""
    def feed(self, a_bytes, scale_a, b_bytes, scale_b, last: bool): ...
    def pop(self) -> BlockAccResult | None: ...

# highprec.py
def exact_block_value(a_bytes, scale_a, b_bytes, scale_b) -> Fraction:
    """OCP 语义下的精确数学值（不模拟硬件流水），用于精度章节。"""
def relative_error(rtl_fp32_bits: int, exact: Fraction) -> float: ...
```

## 与 RTL 的位级一致性怎么保证

1. **逐模块对齐**。cocotb smoke 把 `mxfp8_decode` / `mxfp8_mul` / `mxfp8_block_acc` 当作"被 DUT"，Python 内部的 `decode_e4m3` / `mul_pair` / `run_block(mode="stream")` 作为预期，全部用整数比，不走 host float。
2. **NaN 与溢出处理走粘滞通道**。`StreamAccRef` 模拟 `stream_nan_sticky` / `stream_shift_overflow_sticky` 的行为，在 `last` 时落到输出，与 `rtl/mxfp8_block_acc.v` 一致。
3. **FP32 打包以模式比对**。golden 输出 `fp32_bits: int`（32-bit），cocotb 用 `int(dut.acc_fp32_out.value)` 直接 `==`，不允许 ULP 容差。RNE 在 `pack.py` 内部模拟 `round_to_24` 的实现细节（guard/round/sticky + LSB tie-to-even）。
4. **stream-acc 不做 CPA 优化模拟**。RTL 在 CSA 域累加，只在最后做一次 CPA + LZA + pack；Python 直接用大整数累加再 pack，结果等价（因为 CSA 与等价 CPA 数值相同）。
5. **常量必须从 `consts.py` 集中导入**。一旦 RTL 改 `COMMON_EXP` 或 `STREAM_ACC_W`，只改一个地方。

## 与 cocotb 的接线

```python
# tb/cocotb/block_acc/test_block_acc.py 的骨架
from model.python.mxfp8 import StreamAccRef

@cocotb.test()
async def block_acc_random(dut):
    ref = StreamAccRef()
    # ... 喂 N 个 block，喂 last_in
    # 每个 valid_out 周期 pop 一个期望值，和 dut.acc_fp32_out 比对
    expected = ref.pop()
    got = int(dut.acc_fp32_out.value)
    assert got == expected.fp32_bits, ...
```

`PYTHONPATH` 由各 cocotb `Makefile` 自己注入：`export PYTHONPATH := $(ROOT_DIR)/model/python:$(PYTHONPATH)`。

## 实施顺序

按这个顺序写，每写完一层就有可跑的单测，且与 cocotb smoke 一一对应：

1. `consts.py` + `decode.py` → `test_decode_roundtrip.py`（256 个字节全枚举）
2. `mul.py` → `test_mul_vs_table.py`（256×256 全枚举与 host float 做粗对照，再与 RTL `mxfp8_mul` 做位级对齐）
3. `align.py` + `pack.py` → `test_pack_unit.py`（定向 + 随机）
4. `block.py` 的 `mode="block"` 路径 → 与 `model/cpp/` 做交叉验证（手动对 subnormal exp_calc 差异打补丁）
5. `stream.py` + `block.py` 的 `mode="stream"` 路径 → 接 cocotb `block_acc` 长向量测试
6. `highprec.py` → 用于赛题第 III 条的相对误差报告

第 1–4 步**不依赖任何模拟器**，纯 Python，可以在装好 Python 3 后立刻动工，与本机 cocotb 环境调通解耦。
