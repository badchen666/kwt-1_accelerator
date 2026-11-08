# KWT-1 VXE：Softmax／LayerNorm 双模式复用清单

## 1. 结论

可以把现有 Softmax 的 **S Vector FIFO、概率双 Buffer 的物理存储、Entry Packer 框架和 Activation Buffer 写回通路** 纳入双模式 VXE，但不能只做输入选择：

- **S Vector FIFO**：RAM、输入 Tile 缓冲、输出预取队列可以复用；credit 和 last 协议必须按 LayerNorm 的 64 维行重新参数化。
- **概率双 Buffer**：总容量恰好能保存一个 `4 行×64 维×16 bit` 的 LayerNorm 工作集；两个 Bank 应从“概率乒乓 Block”重组为“同一行组的前后半行”，并支持三遍读取。
- **量化与写回**：8 路 Entry 组装、1024 bit Entry、scale 写回、backpressure 和 Activation Buffer 直写可以复用；无符号概率 E4M3 编码器不能直接处理 LayerNorm 的有符号数据。
- **LayerNorm 计算核心**：bias＋残差、均值、方差、rsqrt、γ／β仿射和有符号 MXFP8 编码均需新增。
- Softmax 与 LayerNorm **分时复用**。模式切换前，S FIFO、行 Buffer、计算流水和 Packer 必须全部排空。

这是一份微架构复用方案，不修改当前 RTL，也不代表 LayerNorm 的定点格式和精度已经验收。

## 2. 双模式数据通路

```text
Softmax 模式
QK·Kᵀ ACC65 → SQ8.8 Packer ─┐
                            ├→ S Vector FIFO → mode 分流
普通 GEMM ACC65             │       │
  → bias＋残差 → FX16 ──────┘       │
                                    ├─ SM：行最大值 → exp／行和／倒数 → 归一化
                                    │       → 概率双 Buffer（2×4×32）
                                    │
                                    └─ LN：概率双 Buffer 重组为 4×64 行工作区
                                            → 均值 → 方差／rsqrt
                                            → 归一化＋γ／β（第三遍原位写回Y并统计max-abs）
                                            → 完整Block完成后送共享量化器

两路汇合
  → 模式化 MXFP8 编码
      SM：unsigned UQ1.15 概率编码
      LN：signed max-abs＋有符号 E4M3／RNE
  → Entry Packer → Activation Fill Arbiter → Activation Buffer
```

## 3. 模块级复用清单

| 模块 | 分类 | 可复用内容 | 必须修改或新增的内容 |
|---|---|---|---|
| S Vector FIFO 数据 RAM | 原样复用 | 128 项、每项 128 bit 数据；两个 64 bit 1R1W Bank | 无 |
| S Vector FIFO metadata | 原样复用为主 | 每项 20 bit metadata 的存储结构 | 字段解释随 LN 的 pair 范围变化；若增加模式字段，需重新核对宽度 |
| 输入 Tile 缓冲与输出预取 | 原样复用 | 两项 Tile 输入缓冲、同步 RAM 读、两项输出预取队列 | 无；必须继续遵守输入无 ready 时的 credit 预留约束 |
| S FIFO group credit | 修改复用 | `occupancy＋reserved` 的预留机制 | Softmax 每组 50 Entries；LayerNorm 每组 32 Entries |
| S FIFO last／pair 协议 | 修改复用 | pair 顺序和组边界检查机制 | Softmax 最后 pair＝49；LayerNorm 最后 pair＝31 |
| Softmax max／exp／sum／recip／normalize | 原样复用，仅 SM | 现有 Softmax 计算核心 | LN 模式旁路；不能复用为 LN 均值或方差 |
| 概率双 Buffer 数据阵列 | 修改复用 | `2×2048 bit＝4096 bit＝512 B` | Bank0 保存前 32 维，Bank1 保存后 32 维；改为完整行组有效和多遍寻址读取 |
| 概率 Block 最大值逻辑 | 原样复用，仅 SM | 每个 Block 的 unsigned max | LN 不使用；LN 量化需要 signed max-abs |
| LN bias＋残差 | 必须新增 | 可接在现有 ACC65／FX16 输入通路上 | 输出冻结为 S16.F11，RNE；越界显式报错 |
| LN 求和与均值 | 必须新增 | 可复用 8 路数据流节拍 | SUM_X 为 S22.F11，M 为 S16.F11 |
| LN 平方差与方差 | 必须新增 | 可复用 8 路数据流节拍 | C 为 S17.F11，SUM_SQ 为 U38.F22，V 为 U36.F26 |
| LN rsqrt | 必须新增 | 可在第二遍后流水计算 | R 为 U16.F10，`RNE(sqrt(2^46/V))`；非恒定低方差越界报错 |
| LN 归一化＋γ／β | 必须新增 | 第三遍原位写回 Y 并统计 Block max-abs | N 为 S16.F12，G／B 为 S16.F13，Y 为 S16.F11 |
| Softmax probability E4M3 | 原样复用，仅 SM | 当前 unsigned UQ1.15 编码路径 | 不得用于有符号 LN 数据 |
| LN signed E4M3 | 必须新增 | 可复用 8 路编码器所在流水位置 | 符号、绝对值、signed range、负数 RNE、范围错误和无效行填充 |
| LN scale 选择 | 必须新增 | 可复用每行一个 scale 的调度框架 | 完整 32 元素 Block 的 signed max-abs 得到后才能选择 scale |
| Entry Packer | 修改复用 | 8 路编码节拍、1024 bit Entry 组装、输出保持和 backpressure | LN 每行 2 Blocks，每四行组 2 Entries；地址为 `row_group×2＋block_index` |
| Activation Fill Arbiter／Buffer | 原样复用为主 | Entry、scale 写回和下游 backpressure | 核对 LN 目标 bank、entry 地址和组结束条件 |
| 模式控制与排空 | 必须新增 | 可复用现有 busy／valid／protocol_error 状态 | `mode`、`drain_done`、全链路空状态、切换保护和错误粘滞位 |

## 4. S Vector FIFO 参数化

当前每项为 `4 行×2 列×16 bit＝128 bit`，另有 20 bit metadata。LN 数据解释为 S16.F11。

一个 LayerNorm 四行组的数据量为：

```text
4×64×16 bit＝4096 bit＝32 Entries
```

因此 128 项数据 RAM 最多容纳 4 个 LayerNorm 四行组。两种模式的组协议如下：

| 参数 | Softmax | LayerNorm |
|---|---:|---:|
| 行维度 | 99 | 64 |
| 每组 FIFO Entries | 50 | 32 |
| 最后 Column Tile | 24 | 15 |
| 最后 Pair Index | 49 | 31 |
| 四行组数量 | 25 | 25 |
| 有效数据行数 | 99，最后组 3 行 | 99，最后组 3 行 |

**注意**：S FIFO 是输入弹性缓冲，不是 LayerNorm 的多遍工作存储。完整行组进入行工作区后，后续输入可以继续占用 S FIFO，但不能依赖 S FIFO 随机回读前一组数据。

## 5. 概率双 Buffer 的 LayerNorm 映射

当前容量：

```text
2 Bank×4 行×32 列×16 bit＝4096 bit＝512 B
```

LayerNorm 一个四行组也需要 4096 bit，因此推荐：

| 物理 Bank | Softmax 解释 | LayerNorm 解释 |
|---|---|---|
| Bank 0 | 一个 4×32 概率 Block | 当前 4×64 行组的第 0～31 维 |
| Bank 1 | 另一个独立概率 Block | 当前 4×64 行组的第 32～63 维 |

必须修改的协议：

1. `pair_index=0…31` 全部接收完成后，才置完整 LayerNorm 行组有效。
2. 两个 Bank 在 LN 模式下属于同一个行组，不再独立乒乓切换。
3. 读侧支持三遍顺序寻址，而不是读出一次就释放。
4. 第三遍将 Y 原位写回行 Buffer，并在完整 Block 后送 Packer；最后一个 Entry 被接受后才释放行组。
5. 当前行组占用两个 Bank 时，后续输入由 S FIFO 缓冲；不得覆盖正在统计或归一化的数据。
6. 现有 `pair_index=15／31` 边界与前后半行相符，但 LN 不能再把 pair 15 当作完整行组结束。

## 6. LayerNorm 三遍数据流

以 8 路并行、4 行×64 维为例：

| 阶段 | 读取 | 计算 | 写回／输出 |
|---|---|---|---|
| 第一遍 | 4×64 输入 | 64 维求和、均值 μ | 每行保存 μ |
| 第二遍 | 同一 4×64 输入 | `(x−μ)²` 累加、方差、rsqrt | 每行保存 rsqrt |
| 第三遍 | 同一 4×64 输入 | `(x−μ)·rsqrt·γ＋β` | Y 原位写回并统计 max-abs；完整 Block 后送 signed MXFP8 编码 |

理论数据拍数：

```text
每遍：4×64／8＝32 cycles／四行组
三遍：96 cycles／四行组
25 组：2400 cycles
```

动态 scale 必须等待完整 32 元素 Block 的 max-abs。允许 Bank0 量化与第三遍 Bank1 计算重叠；不增加输出副本时，量化排空约增加 400～800 cycles／次 LN，rsqrt、backpressure 和控制开销另计。此前约 2500 cycles 的理想估算不再作为性能承诺。

## 7. MXFP8 写回边界

LayerNorm 每行 64 维，对应 2 个 32 元素 MXFP8 Block：

- `block_index=0、1`；每个 Block 有 16 个 Pair。
- 每个四行组输出 2 个 1024 bit Entry，`fill_entry＝row_group×2＋block_index`。
- 99 行共 25 个四行组，因此输出 50 个有效 Entry。
- 最后一组只有 3 个有效行，无效行使用项目零码 `0x80` 和 scale 127。
- Softmax 的固定 scale＝1 软件实验只支持 Softmax 概率输出，不能外推到 LayerNorm。
- LayerNorm 使用完整 Block 的 signed max-abs、动态 scale 和有符号 E4M3 RNE 路径。

## 8. 存储与数值注意事项

### 存储

- S FIFO 数据容量：`128×16 B＝2048 B`。
- S FIFO metadata：`128×20 bit＝2560 bit＝320 B`。
- LN 行工作区：复用现有概率双 Buffer 的 512 B，第三遍原位写回 Y，不新增 2048 bit 输出副本。
- γ／β：`2×64×16 bit＝256 B／层`，可使用小寄存器组或从共享 SRAM 小流量读取。

### 数值

定点格式、中间位宽和接口已冻结为 `LN64-FX16-S11-G13-R10-v1`：X／Y 为 S16.F11，G／B 为 S16.F13，N 为 S16.F12，R 为 U16.F10；SUM_X 为 22 位，SUM_SQ 为 38 位，V 为 36 位。完整规则见 `vxe_design/LayerNorm_FX16定点与三遍流水接口冻结规格.md` 和 `vxe_design/ln_fx16_config.json`。

该冻结用于 RTL 实现，**不代表完整 KWT-1 的 FX16 精度已经通过验收**。

## 9. 建议验收点

1. **协议验收**：SM／LN 各跑边界组、最后三行组、连续 backpressure 和模式切换；无覆盖、丢失、重复和 pair 错位。
2. **存储验收**：LN 三遍读取期间行工作区保持稳定；S FIFO credit 永不超预留；模式切换必须等待 `drain_done`。
3. **数值验收**：LN 定点结果对软件定点参考逐元素比对，再进行完整 KWT-1 精度回归。
4. **写回验收**：LN 每四行组 2 Entries，99 行共 50 Entries；data、scale、bank、address、last 一致。
5. **性能验收**：以真实 Attention 流程测量 LN 周期、S FIFO 占用、Packer backpressure 和共享 SRAM 带宽，不用理想估算替代实测。

## 10. 核对依据

- `attention_top/rtl/softmax/softmax_s_vector_fifo.sv`
- `attention_top/rtl/softmax/softmax_probability_block_buffer.sv`
- `attention_top/rtl/softmax/softmax_mxfp8_entry_packer.sv`
- `attention_top/rtl/softmax/softmax_probability_e4m3.sv`
- `attention_top/rtl/softmax/softmax_probability_scale.sv`
