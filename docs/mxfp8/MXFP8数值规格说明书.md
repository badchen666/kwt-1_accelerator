# MXFP8 数值规格说明书（mxfp_v3_5_icg）

> 用途：KWT-1 加速器赛题数值方案的唯一硬件依据。后续软件数值模型（精度实验 + 逐位验收）必须与本文件完全一致。
> 依据来源：远程服务器 `user005@10.17.18.56:work/mxfp_v3_5_icg` 的 `rtl/`（25 个 Verilog 文件）、`model/python/mxfp8/`（Python golden model）、`docs/golden_model.md`、`docs/rfc/0001_weight_scale_interface.md`。本地副本位于 `mxfp_ref/`。
> 版本：2026-10-15，对应 mxfp_v3_5_icg 当前 RTL（2026-07-25 时间戳）。

---

## 1. 数据格式

### 1.1 元素格式：E4M3（OCP MX v1.0 §6.1）

| 字段 | 位 | 说明 |
|---|---|---|
| sign | [7] | 符号 |
| exp | [6:3] | 4 位指数，bias = 7 |
| mant | [2:0] | 3 位尾数 |

- 正规数：`value = (-1)^s × (1 + mant/8) × 2^(exp-7)`
- 次正规数（exp=0 且 mant≠0）：`value = (-1)^s × (mant/8) × 2^(-6)`
- 零：exp=0 且 mant=0（±0 均存在）
- **无 Inf**；唯一 NaN 编码：exp=0xF 且 mant=0x7（即 0x7F / 0xFF）
- 数值范围：正规数 max ≈ ±448（1.75×2^8），最小正规数 2^-6，最小次正规数 2^-9

依据：`rtl/mxfp8_decode.v:19-22`、`model/mxfp8/decode.py:33-50`。

### 1.2 块尺度格式：E8M0（OCP MX v1.0 §5.4）

- 8 位纯指数，bias = 127，即 `scale_value = 2^(scale-127)`；每 32 个元素共享一个 E8M0 尺度（BLOCK_SIZE = 32）
- OCP 规定 0xFF 为 NaN 编码。**但注意：本单元 RTL 不对尺度做 NaN 解码**——尺度字节直接进入指数加法器（`rtl/mxfp8_block_acc.v:279-282`），scale=0xFF 表现为 2^128 的指数放大，最终走溢出路径输出 ±Inf，而不会触发 NaN 粘滞。Python golden 与 RTL 行为一致（`model/mxfp8/block.py:185` 直接加尺度）

### 1.3 存储/接口组织

- 每个 block：32×8bit 元素（256 bit 打包总线）+ 8 bit 尺度
- 运算单元为 **MXFP8 × MXFP8 同格式乘加**：A、B 两个操作数都必须是 E4M3 + E8M0 块尺度，**不支持 MXFP8 × FP16 等混合精度输入**
- FP32 → E4M3 量化与 E8M0 尺度推导 **不在 RTL 内**，由主机/软件完成——量化舍入规则是我们的设计自由度（建议 RNE），一旦定案必须写入软件数值模型并固定

---

## 2. 硬件数据通路数值语义（`rtl/mxfp8_block_acc.v`，USE_ACC 流式路径）

`mxfp8_block_acc.v:1` 定义了 `` `define USE_ACC ``，**流式累加路径是当前生效配置**；文件尾部的单 block 非流式路径（`fp32_pack.v`，22 位累加）未被使用。

数据通路共 6 级，数值规则逐级如下（RTL 行号为本地副本 `mxfp_ref/rtl/` 内行号）：

### 第 1 级：解码（mxfp8_decode.v）

- 次正规数：`exp_calc = 1`，`mant_calc = {0, mant3}`（注意：exp_calc 取 1 而非 0，与 OCP 语义等价但实现上是有意为之，见 golden_model.md 的对照表）
- 正规数：`exp_calc = exp`，`mant_calc = {1, mant3}`

### 第 2 级：逐lane乘法（mxfp8_mul.v）

- `sign = sA ^ sB`；`exp_prod = exp_calc_A + exp_calc_B`（5 bit）；`mant_prod = mant_calc_A × mant_calc_B`（4b×4b→8 bit，**精确无舍入**）
- 零或 NaN 的 lane：寄存时 `exp_prod_reg` 与 `mant_prod_reg` 被清 0（`mxfp8_block_acc.v:235-236`）——即这些 lane 不参与最大指数选举与累加，但 NaN 标志进入粘滞链

### 第 3 级：块内对齐（max32_exp.v + rshift_jam_16）

- `max_exp = max(exp_prod_reg[0..31])`（`mxfp8_block_acc.v:262-265`）
- 每 lane：`shift = max_exp - exp_prod_reg`；`extend_mant = {mant_prod, 8'b0}`（补 8 个 guard bit 成 16 bit）；`aligned = rshift_jam_16(extend_mant, shift)`
- **rshift_jam_16 是 sticky-jam 而非舍入**：移出的低位全部 OR 进 LSB（`mxfp8_block_acc.v:132-146`）。shamt=0 直通；shamt≥16 输出 `|value`。**这是通路中第一处误差源**（单向、每 lane 最多 1 个 16-bit LSB）
- 符号施加：负 lane 取反加一，成 17 bit 有符号数

### 第 4 级：块内累加（wallace_adder_tree.v）

- 32×17 bit → Wallace CSA 树 → 23 bit 进位保存（sum, carry）两行
- 数学上**精确无损**（17 bit 值 ×32 最坏需 22 bit，23 bit 行宽足够）
- 块指数：`acc_sum_exp = max_exp + scale_A + scale_B - 282`，其中 EXP_OFFSET=282 = (3+7)×2 + 127×2 + 8（隐含位 3、E4M3 bias 7、E8M0 bias 127、guard 8）

### 第 5 级：跨 block 流式累加（wallace_variable_shifter.v + csa5_3_stream_acc.v）

- 每个 block 的 23 bit (sum, carry) 先对齐到公共指数 **COMMON_EXP = -32**：
  - `acc_sum_exp > -32`（左移）：移位量 ≤ 41（=64-23）时精确；> 41 判溢出，输出清 0，置 overflow
  - `acc_sum_exp < -32`（右移）：对绝对值做 jam sticky 右移再补符号（`wallace_variable_shifter.v:61-83`）。**第二处误差源**。underflow 标志产生但不传播（jam 已把信息留在 LSB，属于设计意图）
- 对齐结果进入 64 bit（+2 溢出保护位）进位保存流式累加器；每个 valid 拍累加一个 block，`last_in` 拍塌缩输出并清零。溢出为粘滞标志
- K 维点积 = 连续喂 K/32 个 block，最后一个 block 置 `last_in`

### 第 6 级：FP32 打包（mxfp8_fp32_pack.v，2 级流水）

64 bit 有符号累加值（基数 COMMON_EXP=-32）+ LZA 前导零计数 → IEEE 754 binary32：

| 优先级 | 条件 | 输出 |
|---|---|---|
| 1 | NaN 粘滞 | 0x7FC00000（正 qNaN，**丢弃符号**） |
| 2 | 累加值为 0 | ±0（保留符号） |
| 3 | 溢出粘滞 | ±Inf（保留符号） |
| 4 | 无偏指数 > 127 | ±Inf |
| 5 | ≥ -126 | 正规数：**RNE**（guard + sticky + LSB tie-to-even，`round_to_24`），舍入进位使尾数溢出则指数 +1，再查 > 127 → Inf |
| 6 | < -126 | 次正规路径（COMMON_EXP=-32 下实际不可达，为参数化预留） |

**RNE 是通路中第三处也是最后一处误差源**，每个点积结果只发生一次。

### 输出格式

- 每个 lane 每个完整点积输出 **1 个 FP32（32 bit）**——即单元输出精度高于输入精度，层间再量化回 E4M3 由软件/主机完成
- 整条通路流水线深度 7 拍、II=1，纯前馈无数据相关旁路 → 时序不影响数值，软件模型无需模拟流水，只需模拟数据流语义

---

## 3. 阵列级组织（mxfp8_llmt.v / mxfp8_mxe.v）

- **mxfp8_llmt**（单 lane）：1 个 block_acc + 本地 FP32 finalizer。输入 A 块（数据）+ B 块（权重）各带独立 8 bit 尺度
- **mxfp8_mxe**（16 lane 阵列）：
  - `data_in` 256 bit + `scale_data_in` 8 bit：同一激活块**广播**到 16 个 lane
  - `weight_in` 16×256 bit + **`scale_weight_in` 16×8 = 128 bit：16 路权重尺度各自独立**（RFC-0001 已在该版本落地，mxfp8_mxe.v:14 确认位宽为 [16*8-1:0]）
  - 权重双 bank 乒乓缓冲，支持流式切换
  - 每拍产出 16 个长度为 32 的部分点积；K=64 需 2 拍、K=256 需 8 拍（last_in 收尾）
- **对 KWT-1 的 GEMM 映射**：16 lane 一次算 16 个输出元素的一段 K=32 点积。d=64 → QKV 投影/输出投影每个输出元素 2 个 block；FFN 64→256 每个输出元素 2 个 block；FFN 256→64 每个输出元素 8 个 block；注意力 QK^T/AV（K=64）2 个 block

---

## 4. 误差来源汇总与定量界

| # | 位置 | 机制 | 性质 | 界 |
|---|---|---|---|---|
| 1 | 主机侧 FP32→E4M3 量化 | RNE（我们定） | 每元素相对误差 | ≤ 2^-4 = 6.25%（max），RMS ≈ 2-3.6% |
| 2 | 块内对齐 rshift_jam_16 | jam sticky | 每 lane 单向 | < 1 LSB(16 bit) = 2^-8（相对该 lane 最大元素 ≤ 2^-8） |
| 3 | 跨 block 对齐 shifter | jam sticky | 每 block 单向 | < 1 LSB（64 bit 下相对可忽略，仅当块间指数差大时损失小 block 信息） |
| 4 | FP32 打包 RNE | 舍入 | 每输出一次 | ≤ 2^-25 相对（FP32 精度级，可忽略） |

块内累加（Wallace 树）与跨 block CSA 累加本身**数学精确**；乘法**精确**。误差集中在三处 jam/RNE，且全部是确定性的、可在软件中逐位复现的。

---

## 5. 对 KWT-1 赛题的直接含义

1. **"仅权重 MXFP8"（计划中的 E1 实验）硬件上不可行**：单元只支持 MXFP8×MXFP8。E1 仍值得在软件中做（分离权重/激活量化各自贡献），但最终落地方案必须是 E2/E3 形态（激活也量化），或用 M3 残差分解时的"主项+残差项"均为 MXFP8。
2. **激活必须解决 FP32→E4M3 的在线量化**：LayerNorm/Softmax/GELU 输出（高精度域）→ E4M3 的量化规则是我们要自己定死的部分（RNE + 每 32 元素 E8M0 尺度推导规则），RTL 不代劳。
3. **层间精度恢复点是免费的**：单元输出 FP32，LayerNorm/Softmax/GELU 可以在 FP32/高精度域完成后再量化回 E4M3——与报告"敏感算子高精度保护"的策略天然兼容。
4. **PostNorm 激活范围膨胀对尺度推导友好**：E8M0 尺度动态范围 2^-127 ~ 2^127，块内离群值不会溢出格式，但会压缩块内小元素的有效尾数——M1（per-channel 预缩放）备案依旧有效。
5. **逐位一致验证已有现成基座**：`model/python/mxfp8/` 是与 RTL 对齐过的 Python golden（decode/mul/align/pack/block/stream 六层，外加 Fraction 高精度参考 highprec.py），阶段 2/3 的软件数值模型直接以它为 GEMM 内核，不必从零写。

---

## 6. 验收记录（由整理人对照 RTL 逐条核查）

验收方法：每一条规格给出 RTL 证据（文件:行号）与 golden model 对应实现，核对二者语义一致。核查时间 2026-10-15。

| # | 规格条目 | RTL 证据 | golden 证据 | 结论 |
|---|---|---|---|---|
| 1 | E4M3 编码/解码规则（含次正规 exp_calc=1） | mxfp8_decode.v:19-25 | decode.py:33-50 | ✅ 一致 |
| 2 | E4M3 无 Inf，NaN=0x7F/0xFF | mxfp8_decode.v:19-20 | decode.py:41 | ✅ 一致 |
| 3 | E8M0 尺度无 NaN 捕获，直接进指数加法 | mxfp8_block_acc.v:279-282 | block.py:185 | ✅ 一致（与 OCP 有偏差，已记录为实际行为） |
| 4 | 乘法精确（4b×4b→8b，指数 5b 相加） | mxfp8_mul.v:24-28 | mul.py:23-33 | ✅ 一致 |
| 5 | 零/NaN lane 的 exp/mant 寄存清 0 | mxfp8_block_acc.v:235-236 | block.py:166-170 | ✅ 一致 |
| 6 | 块内对齐为 jam sticky，非舍入 | mxfp8_block_acc.v:132-146 | align.py:21-37 | ✅ 一致（C++ ref 为 round-half-up，已弃用） |
| 7 | GUARD_BITS=8，extend_mant 16 bit | mxfp8_block_acc.v:271 | block.py:179，consts.py:13 | ✅ 一致 |
| 8 | EXP_OFFSET=282 | mxfp8_block_acc.v:282 | consts.py:29 | ✅ 一致 |
| 9 | Wallace 树 32×17b→23b，数学精确 | wallace_adder_tree.v（23b 行宽） | block.py:86-121（逐 CSA 镜像） | ✅ 一致 |
| 10 | COMMON_EXP=-32，STREAM_ACC_W=64 | mxfp8_block_acc.v:38-39 | consts.py:34-37 | ✅ 一致 |
| 11 | 跨 block 左移溢出阈值 41、溢出清 0 | wallace_variable_shifter.v:56,99-101 | block.py:227-230 | ✅ 一致 |
| 12 | 跨 block 右移 jam sticky、underflow 不传播 | wallace_variable_shifter.v:76-79；mxfp8_block_acc.v 中 shift_underflow 悬空 | stream.py:87（忽略 und_right） | ✅ 一致（设计意图） |
| 13 | 流式累加 64b+2 保护位 CSA、溢出粘滞、last 塌缩清零 | csa5_3_stream_acc.v:85-116 | stream.py:85-132 | ✅ 一致 |
| 14 | FP32 打包特殊值优先级 NaN→0→Inf→exp>127 | mxfp8_fp32_pack.v:150-157 | pack.py:66-89 | ✅ 一致 |
| 15 | RNE 规则 guard && (sticky \|\| LSB) | mxfp8_fp32_pack.v:126-127 | pack.py:55-56 | ✅ 一致 |
| 16 | NaN 输出丢符号（0x7FC00000） | mxfp8_fp32_pack.v:151 | pack.py:67 | ✅ 一致 |
| 17 | 输出为 FP32，无片内再量化 | mxfp8_block_acc.v:24（acc_fp32_out） | — | ✅ 确认 |
| 18 | 16 路权重尺度独立（128 bit 接口） | mxfp8_mxe.v:14,28 | RFC-0001 目标方案 | ✅ 已落地（RFC-0001 实施完成） |
| 19 | USE_ACC 流式路径为生效配置 | mxfp8_block_acc.v:1 `` `define USE_ACC `` | golden_model.md | ✅ 确认（非流式 fp32_pack.v 路径未使用） |
| 20 | 单元仅支持 MXFP8×MXFP8 | mxfp8_llmt.v:8-12（A/B 同构接口） | — | ✅ 确认（E1 仅作软件分离实验） |

### 验收中发现的注意事项（不阻塞，需在设计中遵守）

1. **C++ 参考模型不可用作 golden**：`model/cpp/mxfp8_block_acc_ref.cpp` 有两处与 RTL 的已知偏差（次正规 exp_calc、对齐 round-half-up vs jam），golden_model.md 已明确弃用，软件数值模型一律以 Python golden + RTL 为准。
2. **E8M0 尺度 0xFF 不触发 NaN**：量化器应避免产生 0xFF 尺度（正常数据不会达到），软件模型按"直接参与指数加法"模拟即可。
3. **三处 jam/RNE 误差全部确定性可复现**，满足赛题"RTL 与软件数值模型逐位一致"的前提，无需 RTL 修改。
4. **主机侧量化规则待定**：FP32→E4M3 的舍入（建议 RNE）与 E8M0 尺度推导规则（建议 `scale = floor(log2(maxabs)) - 8` 类规则并 clamp 到 [0, 254]）属于阶段 1/2 要定案并写入本文件修订版的内容。

**验收结论：本规格说明书与 mxfp_v3_5_icg 当前 RTL 及 Python golden model 三方一致，可作为 KWT-1 数值方案设计的依据。阶段 0 完成。**

---

## 7. 主机侧量化规则（v1.1 定案，2026-10-15）

第 6 节注意事项 4 的定案。FP32→E4M3 量化与 E8M0 尺度推导在 RTL 之外完成（权重离线、激活在主机/高精度域在线），规则如下，软件数值模型与未来的硬件量化器都必须逐位复现。

### 7.1 分块

- 沿 GEMM 的 **K 维（内积维）连续 32 个元素**为一个 block，共享一个 E8M0 尺度；K=64 → 2 个 block，K=256 → 8 个 block，与单元接口的 block 组织一一对应。
- 权重与激活使用**同一套规则**（v1.1 基线；若阶段 2 实验表明需要分裂，再修订）。

### 7.2 尺度推导（无饱和规则）

对一个 block 的元素集合 `x[0..31]`：

```
m = max(|x[i]|)
若 m == 0：        scale byte S = 0，全部元素量化为 0x00
否则：
  e = ceil(log2(m / 448))        # 448 = E4M3 最大正规数（0x7E）
  S = clamp(e + 127, 0, 254)     # 严格避开 0xFF（RTL 不对其做 NaN 捕获）
  e' = S - 127                   # clamp 后实际生效的指数
```

性质（不变量）：

1. **永不产生 NaN 编码**：m/2^e' ≤ 448 恒成立，元素量化结果落在合法编码集内，0x7F/0xFF 不可能出现；
2. **永不饱和**：无需裁剪，量化是可逆映射（除 RNE 舍入外无额外信息损失）；
3. 块内最大元素缩放后落在 (224, 448]，格式动态范围利用充分。

### 7.3 元素量化

```
y = x / 2^e'
q = E4M3_RNE(y)
```

- **RNE（round-to-nearest, ties-to-even）**：最近舍入，等距时向偶数尾数舍入；
- 支持次正规输出：|y| < 2^-6 时按次正规网格（步长 2^-9）RNE，|y| < 2^-10 舍入为 0；
- 反量化：`x̂ = E4M3_value(q) × 2^(S-127)`。

### 7.4 备选规则（阶段 2 消融用，非基线）

- **A 变体（floor + 饱和）**：`e = floor(log2(m)) - 8`，缩放后最大值 ∈ [256, 512)，超出 448 的元素饱和到 ±448（0x7E/0xFE）。块内最大元素有截断风险，仅在对比实验中使用。

### 7.5 合规性

尺度推导只依赖被量化张量本身（在线 max），不依赖任何数据集统计，属于赛题允许的"数值格式转换"；若后续引入 per-channel 预缩放（备案 M1），其标定只能使用训练划分。
