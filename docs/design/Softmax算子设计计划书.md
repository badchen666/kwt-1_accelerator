# Softmax 向量算子设计计划书

> 当前状态：S0～S3功能验收通过；S4数值与接口检查通过，但**当前面积优先版本未通过原双倒数性能门限**。真实Softmax RTL已接入`attention_top/`，128项S Vector FIFO已通过S1、真实单层Attention及150 MHz同约束DC验证。  
> 当前实现：保留一套4路倒数单元，S Vector FIFO由150减至128项，Exp FIFO为`softmax_exp_fifo128`。当前最大Group II＝55拍、QK credit stall＝51拍、核心周期＝6758拍。S FIFO减深仅使QK结束由6624推迟到6646拍，P_lo／P_hi就绪仍保持6396／6891拍，因此最终周期与150项S FIFO版本完全一致；原测试FAIL仍来自单倒数Group II和stall门限。  
> 当前PPA：SMIC40 TT、150 MHz下总单元面积0.292587 mm²。S FIFO减深相对单倒数／150项S FIFO版本减少12.74%，SRAM宏由24降至16个；相对最初双倒数／150项S FIFO基线0.351444 mm²累计减少16.75%。WNS／TNS为0。详见`softmax_desgin/results/Softmax_DC面积报告.md`。  
> 历史基线：本文后续6638拍、50拍Group II、0个QK credit stall及双倒数S2数据均为**双倒数性能基线**；150项S FIFO／单倒数／6758拍为上一版面积基线，均用于对照。  
> 目标系统：KWT-1 单层 Attention、4 个 4-lane MXE、128-entry Activation／Weight 复用乒乓 Buffer。  
> 算法参考：`softmax_sm99_h8_w128_20261102/`。  
> 数值依据：双倒数S4单层RTL逐位验证及4445条KWT-1全网回归；FX16 Top-1＝97.84026997%，相对E0仅下降0.08998875个百分点。当前调度改动后的100个P Entry与既有基线逐字节一致，未重复运行全网回归。  
> 系统数据流参考：`单层注意力数据流与耗时估算.md`、`attention_top/`。双倒数S4实测与验收边界见`softmax_desgin/results/S4验收报告.md`，当前128项实测见`attention_top/sim/results/sfifo128_attention_results.json`。

---

## 1. 设计背景与本次修订

原计划的 QKᵀ→Softmax 通路为：

```text
MXE 65-bit累加结果
    → FP32 Packer
    → 4×4 FP32 tile
    → FP32→24-bit Q16
    → Softmax
```

该通路存在 FP32 打包和 Q16 转换两次舍入，同时引入 FP32 规格化、尾数舍入和额外流水级。隔离对比已经表明，65-bit 累加结果直接转换到 Softmax 定点格式，可以消除双舍入，并显著降低转换链的面积和关键路径。

本计划将 QKᵀ→Softmax 通路修改为：

```text
MXE 65-bit累加结果
    → Softmax 16位定点Packer
    → 4×4 FX16 tile
    → 本地Softmax向量行Buffer
    → 16位定点Softmax＋内部MXFP8量化
    → P直接写入Activation非活跃复用Bank
```

其他矩阵运算保留原 FP32 输出通路：

```text
Q/K/V、PV/O的65-bit累加结果
    → FP32 Packer
    → FP32写回共享SRAM
    → 外部量化器或后续原有流程
```

因此，MXE 需要增加**累加结果输出格式选择**，而不是全局删除 FP32 Packer。

本次修订同时作如下数值合同调整：

1. Softmax 的输入、级间向量数据和概率存储统一采用 **16 位定点容器**，统称 `FX16`。
2. 不再以原 24-bit Q16 标量核心作为逐位一致目标，改以**已验证的 16 位定点软件模型**作为唯一逐位黄金模型。
3. 原参考核心继续作为算法、LUT、舍入、异常处理和系统数据流参考，不直接复用其 24-bit 数据接口。
4. 之前针对“65-bit→24-bit Q16”的 RTL 向量和 PPA 数值只能证明直接转换路线有效，不能直接作为本次 16 位定点版本的验收结果；新版本必须重新验证和综合。

---

## 2. 设计范围与目标

### 2.1 固定矩阵规模

| 项目 | 数值 |
| --- | ---: |
| Token 数 T | 99 |
| 特征维 D | 64 |
| QKᵀ 输出 | 99×99 FX16 |
| Softmax 分组 | 每组 4 行，共 25 组 |
| 最后一组有效行数 | 3 |
| 每行有效分数 | 99 |
| 每行 MXFP8 Block 数 | 4 |
| P 有效 Block 数 | 396 |
| 含最后一行补齐的硬件 Block 数 | 400 |
| Activation Buffer Entry 数 | 100 |

### 2.2 16 位定点格式定义门槛

本文中的 `FX16` 表示 **16-bit 定点数据容器**，不再表示原参考核心的“24-bit、16 位小数 Q16”。

在 RTL 设计前，必须从已验证软件模型中冻结以下参数：

| 参数 | 必须冻结的内容 |
| --- | --- |
| `F_QK` | QK／8 输入的小数位数、符号位和可表示范围 |
| `F_EXP` | exp 输出的小数位数、符号性和 LUT 系数格式 |
| `F_PROB` | 归一化概率的小数位数、1.0 和零的编码方式 |
| 累加位宽 | 行最大值、exp 行和、倒数及归一化的内部扩展位宽 |
| 舍入规则 | 各次缩放、LUT 插值、倒数和归一化的 RNE／截断规则 |
| 溢出规则 | 饱和或报错、错误码及无效行传播方式 |

**未从软件模型冻结这些参数，不得进入 RTL 算术实现。** 不允许仅因容器是 16 bit，就默认采用 16 个小数位，也不允许 RTL 另行选择 Q4.12、Q8.8 等格式。

内部行求和、倒数和乘法累加允许且必须保留必要的扩展位宽；“16 位定点 Softmax”指元素输入、级间向量、LUT 输出和概率存储为 16 bit，不要求用 16 bit 保存所有中间累加结果。

### 2.3 性能目标

1. 采用 **4 行×2 列／cycle** 的向量计算组织，即每拍处理 8 个元素。
2. 每组 4 行包含 50 个列向量对，稳态目标为：

   ```text
   Group II ≤ 50 cycles
   ```

3. QKᵀ 理想输出调度下，Softmax 不造成额外 MXE 停顿。
4. P_lo 在完整 QKᵀ 结束前准备完毕；P_hi 在 PV_lo 期间准备完毕。
5. S 和 P 均不占用共享 SRAM 读写带宽。
6. QKᵀ 不经过 FP32 Packer，不产生 QK FP32 tile。
7. 目标频率为 150 MHz，最终以当前 SMIC40 工艺和统一顶层约束下的 DC 结果为准。

### 2.4 数值目标

1. 建立新的 16 位定点数值合同，建议版本标识为：

   ```text
   SM99-FX16-LUT256-v1 + QK-ACC65-FX16-PV32-v1
   ```

   最终名称和版本号在 S0 与软件黄金模型一起归档。

2. 对相同有效输入，Softmax RTL 的 S、exp、行和、概率、P E4M3 code 和 E8M0 scale，必须与 **16 位定点软件模型**逐位一致。
3. 向量化只允许改变不同元素的处理并行度，不得改变软件模型定义的最大值、有效元素集合、exp 表、缩放、舍入、饱和和 MXFP8 编码。
4. 原 24-bit 参考核心与 FP32 Softmax 仅用于误差对照，不再要求与新 FX16 RTL 逐位一致。
5. 完整单层必须重新统计 P、PV 相对 FP32 的误差，并通过完整 KWT-1 回归确认最终分类精度；不能用单层相对误差代替最终分类准确率。

### 2.5 非目标

本期不包含：

- 输出投影、残差、LayerNorm 和 FFN；
- 可变 token 数或运行时改变矩阵规模；
- 浮点 IEEE-754 完整 Softmax；
- E203、NICE 和 DMA 核心的重新设计；
- 对现有标量参考核心源文件的修改；
- 全局删除 MXE FP32 Packer 或改变 Q／K／V／PV／O 的原有数值路径。

---

## 3. 总体架构

建议新增独立顶层 `attention_softmax_vector_top`，并在 MXE 累加输出端增加双通路选择：

```text
                         MXE signed 65-bit accumulator
                         实际值：acc×2^-32
                                    │
                    ┌───────────────┴────────────────┐
                    │      result_fmt输出选择         │
                    │ 整个矩阵运算期间保持格式稳定       │
                    └───────────────┬────────────────┘
                                    │
             ┌──────────────────────┴──────────────────────┐
             │                                             │
   result_fmt=FP32                                  result_fmt=FX16
             │                                             │
             ▼                                             ▼
   现有FP32 Packer                                Softmax FX16 Packer
             │                                  65-bit直接缩放＋单次RNE
             ▼                                             │
   4×4 FP32 tile，512 bit                                   │
             │                                             ▼
             │                                   4×4 FX16 tile，256 bit
             │                                             │
             ▼                                             ▼
 Q/K/V、PV/O原有流程                              QK Tile Adapter
                                                   2-tile FIFO／列向量转换
                                                             │
                                                   4行×2列，8个FX16/cycle
                                                             ▼
                                                   4行最大值＋S Vector FIFO
                                                   128项＝2组＋28项余量，偶／奇列双Bank
                                                             │
                                                   4行×2列 FX16/cycle
                                                             ▼
                                                   8×减最大值＋8×exp＋4行求和
                                                             ▼
                                                   Exp Vector FIFO
                                                   128项，逐地址释放，单倒数理想流量可打满
                                                             ▼
                                                   1组×4路倒数单元（面积优先）
                                                             ▼
                                                   8×归一化＋4行Block最大值
                                                   双概率Block Buffer
                                                             ▼
                                                   8×E4M3编码＋4行Scale选择
                                                   1024b Data＋32b Scale
                                                             │
                                                             ▼
                                                   Activation非活跃复用Bank
```

关键设计点：

1. **只有 QKᵀ 选择 FX16 通路**，其余矩阵继续使用 FP32 Packer。
2. QK 的 65-bit→FX16 转换在 MXE 输出端完成，Softmax 内部不再设置 FP32→定点转换器。
3. 直接按 4 行 lockstep 处理，使输出天然形成“同一个 kb、4 个行”的 Activation Entry，不需要额外的 4×4 Block 重排缓存。
4. 未选中的打包通路应通过 valid／clock-gating 条件停止无效翻转；模式选择不得改变公共累加器的数学结果。

---

## 4. MXE 65-bit 累加结果双通路设计

### 4.1 输出模式

建议增加矩阵命令级配置 `cfg_result_fmt`：

| 编码 | 模式 | 数据通路 | 使用场景 |
| --- | --- | --- | --- |
| 0 | `RESULT_FP32` | 65-bit→现有 FP32 Packer | Q、K、V、PV／O及其他共享SRAM输出 |
| 1 | `RESULT_SOFTMAX_FX16` | 65-bit→Softmax FX16 Packer | 仅QKᵀ→本地Softmax |

约束如下：

1. `cfg_result_fmt` 必须随矩阵命令锁存，在一次矩阵运算及其全部输出 drain 完成前保持稳定。
2. 不允许逐元素或逐 tile 随机切换；如确实需要切换，必须先清空累加和输出流水，再重新配置。
3. 两种模式共用同一 65-bit 累加结果、有效行列号、NaN／overflow 状态和 tile 完成条件。
4. 选择器只改变输出打包格式，不得改变累加位宽、舍入前的累加顺序和公共算术结果。
5. FP32 Packer 继续服务其他矩阵，不能因为新增 FX16 通路而从系统中删除。

### 4.2 65-bit→FX16 直接打包

LLMT 累加结果满足：

```text
真实QK值 = acc×2^-32
Softmax输入 = 真实QK值/8
```

若 QK FX16 格式包含 `F_QK` 个小数位，则目标整数编码为：

```text
fx16_code = RNE(acc×2^(F_QK-35))
```

因此：

- `F_QK<35`：算术右移 `35-F_QK` 位，并根据被移出位执行 RNE；
- `F_QK=16`：对应已经验证的算术右移 19 位并执行 RNE；
- 其他小数位数：必须按同一通用公式重新生成黄金向量，不能直接沿用右移 19 位；
- 正负数舍入、溢出、饱和或报错规则必须与软件模型一致。

建议模块为 `acc65_to_softmax_fx16`，输入包括：

```text
acc_sum[64:0]
acc_is_nan
acc_is_overflow
row/col/tile元数据
```

输出包括：

```text
fx16[15:0]
convert_error
row/col/tile元数据
```

### 4.3 输出接口组织

推荐保留 FP32 和 FX16 两条内部数据总线，在 tile 输出边界统一元数据和 valid：

| 信号 | FP32模式 | FX16模式 |
| --- | --- | --- |
| `result_valid` | FP32 tile有效 | FX16 tile有效 |
| `result_fmt` | 0 | 1 |
| `result_data[511:0]` | 4×4×32 bit | 低256 bit存放4×4×16 bit，高位忽略或置0 |
| `result_row/col` | 原有tile坐标 | 同一tile坐标 |
| `result_row_valid` | 原有行有效掩码 | 同一行有效掩码 |
| `result_last` | 原有结束标志 | 同一结束标志 |
| `result_error` | FP32打包错误 | FX16转换／范围错误 |

也可使用独立的 `fp32_tile_valid` 和 `fx16_tile_valid`，但二者不得同拍对同一输出目的端产生冲突。最终命名在 RTL 阶段与 `attention_top` 对齐。

### 4.4 流水与功耗要求

1. FX16 Packer 目标为 1 拍转换流水；FP32 通路保持原有时序，除非集成证明需要调整。
2. 模式选择应尽量放在打包器输入 valid 和输出选择处，避免位于 65-bit 累加关键算术环路。
3. 未选中的打包器不应接收有效输入，降低无效动态功耗。
4. 输出选择 mux 的延迟必须计入集成顶层 DC，不能只使用隔离转换器的时序结论。
5. 新增通路不得降低 MXE 的发射率，也不得假设 Softmax 能随时反压 MXE；空间必须由组级 credit 提前保证。

---

## 5. 参考核心的复用边界

| 参考模块／算法 | 使用方式 | 说明 |
| --- | --- | --- |
| `sm99_qk_fp32.sv` | 不进入新QK数据通路 | 新通路没有FP32输入，也不再使用24-bit Q16输出 |
| `sm99_exp.sv` | 复用算法，重新定点化 | 按16位软件模型重定LUT输入、输出和插值位宽，不能直接假定原模块逐位兼容 |
| `sm99_exp_rom.svh` | 参考生成方法 | LUT系数须与16位软件模型一致；静态逻辑常量不使用运行时`readmemh` |
| 倒数算法 | 复用恢复余数除法思想 | 位宽、舍入和流水按FX16软件合同重新确定 |
| 归一化公式 | 重新实现8路向量运算 | 输入概率和输出均为16位定点，中间乘法保留必要扩展位宽 |
| `sm99_pv_byte` | 复用E4M3编码规则 | 输入概率格式改变后需增加明确映射，并重新逐位验证 |
| `probability_scale` | 每行独立选择 | 每32项使用一个E8M0 scale，全零块scale＝127 |
| `pipeline_sram_1r1w` | 可复用 | 保持同步读、写掩码和读写冲突约束 |
| `attention_softmax_pipe_sram` | 不直接例化 | 标量控制、24-bit输入和128 cycles／行输出均不满足新目标 |
| `kwt_matrix_rows` | 不复用 | 当前输入为4×4 FX16 tile |
| `kwt_score_softmax` | 不复用 | 旧输出顺序与Activation Entry不一致 |

整数 exp 累加没有浮点舍入，因此两个 exp 值并行加入行累加器不会改变数学结果；必须保留软件模型规定的位宽，并加入无溢出断言。

---

## 6. Softmax 向量行 Buffer 设计

### 6.1 为什么存储 FX16

QK 在 MXE 输出端已经转换为 16 位定点，Softmax 不需要再缓存 FP32 或 24-bit Q16。双倒数S4性能基线曾将 S Vector FIFO 由两个行组扩展为三个行组，以消除完整系统调度中的信用等待；当前单倒数面积优先版本已进一步缩减并验证为128项，即2组＋28项余量。以下三组容量计算保留作历史对照：

```text
三组FP32缓存容量：    3×4×99×32 bit = 38016 bit = 4752 B
三组原24-bit缓存容量：3×4×99×24 bit = 28512 bit = 3564 B
三组FX16缓存容量：    3×4×99×16 bit = 19008 bit = 2376 B
```

相对原 24-bit 方案，三组有效 S Buffer 容量仍减少 33.33%，读写位宽也减少三分之一。

### 6.2 基本存储单位：4 行同列向量

定义：

```text
S_col(c) = { S[row0][c], S[row1][c], S[row2][c], S[row3][c] }
```

每个元素为 16 bit，因此：

```text
S_col(c)宽度 = 4×16 = 64 bit
```

一组 4 行包含 99 个有效列，补齐到 100 列：

```text
50个列向量对/组 × 3组 = 150个列向量对
```

### 6.3 偶／奇列双 Bank

| Bank | 存储内容 | 每个地址的数据 |
| --- | --- | --- |
| Even Bank | 列0、2、4、…、98 | 4行×16 bit＝64 bit |
| Odd Bank | 列1、3、5、…、99 | 4行×16 bit＝64 bit |

第 `j` 个列向量对读取：

```text
Even[rd_ptr] → 4行×列(2j)
Odd [rd_ptr] → 4行×列(2j+1)
```

因此每拍取得 4 行×2 列，共 8 个 FX16 元素。`j=49` 时，奇数 Bank 的列99为 padding，不得参与最大值和 exp 求和。

### 6.4 4×4 FX16 Tile 的写入转换

MXE 的一个 FX16 输出 tile 包含 4 行×4 列，共 256 bit。适配器将其转置为 4 个“4 行同列向量”，分两拍写入：

```text
第0拍：列c0→Even Bank，列c1→Odd Bank
第1拍：列c2→Even Bank，列c3→Odd Bank
```

每拍处理 2 列×4 行，只需要 8 个 16-bit 数据通道，不再需要 8 个 FP32→定点转换器。

入口保留 2-entry tile FIFO，用于吸收输出相位和控制气泡。若波形显示可能连续两拍输出 tile，必须通过组级 credit 限制发射，不能依赖不存在的 MXE 输出反压。

### 6.5 容量、带宽和地址

| 项目 | 当前128项冻结值 | 150项历史基线 |
| --- | ---: | ---: |
| 逻辑深度 | 128个列向量对＝2组＋28项余量 | 150个列向量对＝3组 |
| Bank数 | 2 | 2 |
| 每Bank几何 | 128×64 bit | 150×64 bit |
| 数据地址占用 | 2048 B | 2400 B |
| metadata | 128×20 bit＝320 B | 150×20 bit＝375 B |
| 数据＋metadata | 2368 B，不含少量控制寄存器 | 2775 B |
| 合计写带宽 | 2×64＝128 bit/cycle＝16 B/cycle | 16 B/cycle |
| 合计读带宽 | 16 B/cycle | 16 B/cycle |
| FX16 tile平均输入带宽 | 16 B/cycle | 16 B/cycle |
| FX16 tile瞬时输入数据量 | 32 B/tile | 32 B/tile |

当前FIFO使用7-bit读写指针、8-bit occupancy，回卷地址为127，不需要清零数据RAM。组边界仍由每50个列向量对确定。调度器在发射新QK行组前必须预留50项；两次预约后剩余28项credit，最终排空后credit恢复为128。

### 6.6 物理SRAM映射与真实Attention验证

当前两个逻辑Bank均为128×64 bit，采用`RAMTP128X16`拼接：

```text
每Bank：深度1段×宽度64/16＝4个RAMTP128X16
两Bank：共8个RAMTP128X16
物理数据容量：2 KiB
```

150项历史版本需要两个深度段，共16个宏、4 KiB物理数据容量。当前S FIFO与Exp FIFO合计宏数由24降至16，DC确认S FIFO层次面积由114216.6057降至71525.1305 μm²，Softmax总面积由0.335303降至0.292587 mm²。

真实Attention对比结果：

| 指标 | 150项S FIFO | 当前128项S FIFO | 结论 |
| --- | ---: | ---: | --- |
| 核心周期 | 6758 | 6758 | 无增加 |
| QK credit stall | 29 | 51 | 增加22拍 |
| QK结束周期 | 6624 | 6646 | 推迟22拍 |
| P_lo／P_hi就绪周期 | 6396／6891 | 6396／6891 | 不变 |
| PV_lo结束周期 | 7930 | 7930 | 不变 |
| 最大Group II | 55 | 55 | 不变 |
| P Entry | 100个 | 100个，逐字节一致 | 数值不变 |

新增的22拍QK等待被P_hi就绪前的调度余量隐藏。S1两种流量、128项credit、排空、溢出及lint检查均通过。当前原始S4判定仍为FAIL，是因为单倒数Group II＝55且credit stall非0，不能误记为128项S FIFO导致总周期回退。当前结果仍是pre-layout DC与单层RTL验证，不包含完整12层硬件或最终物理签核。

---

## 7. Exp Vector FIFO 与概率 Block Buffer

### 7.1 Exp Vector FIFO

exp 的级间输出统一为 16 bit，因此一个“4 行同列向量”为：

```text
4×16＝64 bit
```

Exp FIFO 采用偶／奇列双 Bank，每拍读写 4 行×2 列。**逻辑深度基线冻结为128个列向量对，并采用逐地址释放**。逐周期stall模型和真实RTL均表明：25组×50项、55拍倒数、2组倒数上下文且无外部stall时，最大占用为105项，128项相对理想峰值保留23项突发余量。完整单层Attention回归证明该深度未增加系统周期，因此不再为额外余量保留160项的8个冗余宏。

| 项目 | 冻结值 |
| --- | ---: |
| 逻辑深度 | 128个列向量对 |
| Bank数／每Bank宽度 | 2／64 bit |
| 逻辑地址容量 | 128×2×64 bit＝2048 B |
| 理想最大占用 | 105项，即1680 B |
| 物理宏映射 | 8个RAMTP128X16 |
| 物理容量／宏面积 | 2 KiB／约0.038822 mm² |

三种候选深度的对比如下。面积仅计算SRAM宏，不包含指针、计数器和控制逻辑：

| 逻辑深度 | SRAM宏数 | 宏面积 | 理想突发余量 | 定位 |
| ---: | ---: | ---: | ---: | --- |
| 128 | 8 | 0.038822 mm² | 23项 | **当前冻结基线** |
| 150 | 16 | 0.077644 mm² | 45项 | 与160同面积，余量更小，不再采用 |
| 160 | 16 | 0.077644 mm² | 55项 | 需要吸收单次55拍反压时的备选 |

在“首次normalize即将开始时发生单次连续stall，期间exp保持1项／拍输入”的模型下，128、150、160项分别可吸收23、45、55拍而不产生exp输入反压，再多1拍即出现1拍反压。无stall时三者均为50拍稳态组间隔、1355拍完成25组；单次stall只增加相应等待，不改变恢复后的50拍组间隔。

持续吞吐不足与有限突发必须区分：在每58拍停8拍的normalize模型下，三种深度最终都反压，稳态组间隔均为58拍，总完成周期均为1555拍。真实RTL测得128／160项的首次exp反压分别为第238／470拍，exp停顿分别为161／121拍，但归一化完成拍数不变。FIFO只能推迟持续服务缺口的反压，不能消除它；此时必须限制上游QK发射或提高下游持续服务能力。

它按普通列向量 FIFO 工作：exp端顺序写，normalize端顺序读。新一组可以覆盖已被归一化读取的旧地址，不必等待整个旧组结束后才释放全部容量。基线不采用整组释放；若后续改为整组预留／释放，不得沿用128项的结论，必须按最大未释放组数重新核算credit，并通过stall波形重新验收。

必须加入以下断言：

- 不得覆盖尚未读取的地址；
- 同一1R1W Bank同拍读写地址不得相同；
- FIFO非空才允许读、未满才允许写；满时先完成读取，再处理同地址写入；
- FIFO空时不得发起有效归一化计算；
- occupancy不得超过128，逐地址释放不得跨越尚未完成归一化的数据。

物理宏与逻辑深度均为128项，地址宽度为7 bit。完整推演、S2／S3实测、完整单层对比和DC面积证据见`softmax_desgin/results/Exp_FIFO深度stall与面积推演.md`。当前KWT-1单层Attention在128／160项下均为6638个核心周期、50拍最大Group II和0个QK credit stall，P Entry逐字节一致；128项DC总面积为0.351444 mm²，相比160项减少0.044362 mm²（11.21%）。若后续数据流改变，仍须重新测量真实SRAM／控制气泡及反压上界。

### 7.2 双概率 Block Buffer

归一化结果需要等本32元素Block的4行最大值全部确定后，才能选择4个scale。设置两个概率Block Buffer：

```text
2 × 4行 × 32列 × 16 bit = 4096 bit = 512 B
```

工作方式：

- normalize向当前Block写入4行×2列概率，并更新每行Block最大值；
- quant同时读取上一个Block；
- 当前Block完成后交换读写角色；
- 该容量较小且需要宽并发访问，优先使用寄存器阵列，不强行映射成小SRAM宏。

---

## 8. 向量计算流水

### 8.1 各阶段资源与吞吐

| 阶段 | 每拍处理量 | 主要资源 | 当前单倒数占用／间隔 |
| --- | ---: | --- | ---: |
| FX16 Tile装载／最大值 | 4行×2列 | 16-bit向量通路、4行最大值 | 50 cycles |
| exp／行求和 | 4行×2列 | 8×FX16 exp、4×扩展位宽行累加器 | 50 cycles，受FIFO反压 |
| 倒数 | 4行并行 | 1组×4路迭代除法器 | 约55 cycles，稳态Group II＝55 |
| 归一化／Block最大值 | 4行×2列 | 8×定点乘法，位宽由软件合同确定 | 50 cycles，等待倒数结果 |
| E4M3量化／Entry打包 | 4行×2列 | 8×E4M3编码器 | 与归一化错位并行 |

当前面积优先版本只保留一组4路倒数上下文，并采用以下调度：

- 保存当前归一化组使用的`ctx_reciprocals`，在该组归一化开始时即可启动下一组倒数；
- 当前组首个归一化向量发射时释放倒数上下文，使下一组倒数与当前组归一化并行；
- `recip_busy`完成拍不得误接收新任务，避免覆盖刚完成的倒数结果；
- 单上下文不再能让约55拍倒数延迟完全隐藏在50拍组间隔内，实测稳态Group II为55拍，128项Exp FIFO在理想流量下达到满占用并产生87拍exp反压。

双倒数性能基线通过A／B两组上下文将倒数延迟跨组隐藏，可保持50拍Group II和0个QK credit stall。若系统优先满足原S4性能门限，应恢复双倒数或提高单组倒数持续吞吐；单纯增加FIFO深度不能消除单倒数的持续服务缺口。

### 8.2 末块提前冲刷

前三块每块包含32列，需要16拍；最后一块只有3个有效列，只需要2拍。

最后一块不得为了凑满32列再执行16拍，而应：

1. 处理列96／97；
2. 处理列98，并将列99及后续位置标记为无效；
3. 立即冲刷该Block；
4. 由打包器并行填入剩余29个零编码。

### 8.3 理想分组时间轴

以下以第0组第一个QK列向量进入Softmax为周期0，不考虑外部停顿：

| 阶段 | 第0组时间 | 说明 |
| --- | --- | --- |
| S装载／最大值 | 0～49 | 50个列向量对 |
| exp／求和 | 50～99 | 与第1组装载并行 |
| 倒数 | 100～154 | 与第1组exp并行 |
| normalize | 155～204 | 与后续组exp并行 |
| P Entry 0 | 约187 | Block 0完成量化 |
| P Entry 1 | 约203 | Block 1完成量化 |
| P Entry 2 | 约219 | Block 2完成量化 |
| P Entry 3 | 约221 | 最后Block提前冲刷 |

稳态后每个新行组间隔50拍，第`g`组最后Entry的理想完成时间约为：

```text
221 + 50×g
```

据此：

- 第15组完成，即P_lo的64行齐备：约971 cycles；
- 完整QKᵀ理想计算结束：约1250 cycles；
- 第24组完成，即P_hi齐备：约1421 cycles。

理想情况下，P_lo不会延长QKᵀ后的等待，P_hi也能被PV_lo的1024拍计算窗口隐藏。以上均为设计目标，新增输出选择和FX16打包后必须以真实RTL波形重新确认。

---

## 9. P Entry 格式与 Activation Bank 映射

### 9.1 Entry 内容

每个Entry对应同一个行组、同一个`kb`，包含4个MXFP8 Block：

```text
行组rg、块号kb
    → row0 block[kb]
    → row1 block[kb]
    → row2 block[kb]
    → row3 block[kb]
```

与当前复用Buffer接口保持一致：

```text
fill_data[r*256 +: 256] = 第r行的32个E4M3编码
fill_scale[r*8 +: 8]    = 第r行的E8M0 scale
```

输出信号为：

```text
fill_valid
fill_bank
fill_entry[6:0]
fill_data[1023:0]
fill_scale[31:0]
fill_last
```

不再需要把Softmax输出拆成独立data／scale写地址，也不经过`dma_quant_buffer_packer`的外部量化数据通道。

### 9.2 地址映射

对行组`rg=0…24`、块号`kb=0…3`：

```text
fill_entry = rg×4 + kb
```

| 数据 | Entry范围 | Entry数 |
| --- | --- | ---: |
| P_lo，行0～63 | 0～63 | 64 |
| P_hi，行64～99（含补齐行） | 64～99 | 36 |
| 合计 | 0～99 | 100 |

### 9.3 Padding规则

1. 每行列99～127的29个位置输出`8'h80`。
2. 第24组只有3个有效行，第4行全部输出零编码。
3. 全零Block的scale为127。
4. padding不参与行最大值、exp求和和Block最大值。
5. 最终形成396个有效Block＋4个补齐行Block，共400个Block。

### 9.4 Bank写入仲裁

当前Activation写入已有DMA Adapter和量化Packer两路来源。Softmax成为第三路后，不能简单将三路`fill_valid`做OR。

需要采用以下任一方式：

- 推荐：增加明确的Activation Fill Arbiter，Softmax侧带entry FIFO和ready／credit；
- 简化：由调度器严格保证三路写窗口互斥，并加入同拍冲突断言和错误状态。

无论采用哪种方式，都必须检查：

```text
Softmax目标Bank ≠ 当前MXE正在读取的Activation Bank
```

禁止覆盖活跃Bank。

---

## 10. 顶层接口计划

以下为逻辑接口，具体命名可在RTL阶段与`attention_top`对齐。

### 10.1 组命令接口

| 信号 | 方向 | 含义 |
| --- | --- | --- |
| `cmd_valid/cmd_ready` | 输入／输出 | 是否允许启动一个4行QK组 |
| `cmd_row_group[4:0]` | 输入 | 0～24 |
| `cmd_valid_rows[2:0]` | 输入 | 通常为4，最后一组为3 |
| `cmd_dst_bank` | 输入 | P目标Activation Bank |
| `cmd_dst_entry_base[6:0]` | 输入 | 通常为`row_group×4` |
| `cmd_tag[15:0]` | 输入 | 调试及完成状态跟踪 |

`cmd_ready`必须综合判断S FIFO credit、内部组描述符、输出entry FIFO和目标Bank所有权，而不能只表示当前控制状态机空闲。

### 10.2 QK FX16 Tile输入

| 信号 | 方向 | 含义 |
| --- | --- | --- |
| `s_valid` | 输入 | 当前为有效QK FX16输出tile |
| `s_data[255:0]` | 输入 | 4×4×16 bit FX16 |
| `s_row_valid[3:0]` | 输入 | 最后一组行有效掩码 |
| `s_col_tile[4:0]` | 输入／适配器生成 | 0～24 |
| `s_last` | 输入 | 当前组最后一个tile |
| `s_convert_error` | 输入 | 65-bit→FX16打包或范围错误 |
| `s_fifo_overflow` | 输出 | 不可恢复的协议／调度错误 |

MXE输出没有真正的ready时，不能假装随时可以反压。必须由QK调度器在组发射前保证空间，并用tile FIFO吸收已知相位差。

### 10.3 MXE格式配置与状态

| 信号 | 方向 | 含义 |
| --- | --- | --- |
| `cfg_result_fmt` | MXE输入 | 0为FP32，1为Softmax FX16 |
| `result_fmt` | MXE输出 | 当前有效tile对应的锁存格式 |
| `result_error` | MXE输出 | 与当前tile对齐的错误状态 |
| `output_drain_done` | MXE输出 | 当前矩阵所有打包流水已排空，可切换模式 |

### 10.4 状态与调试

建议提供：

- `busy`、`done_valid`、`done_tag`；
- `error_valid`、`error_code`、`error_row_group`、`error_row_mask`；
- S／Exp FIFO occupancy；
- 各阶段stall cycle计数；
- 每组首／末Entry周期计数；
- Bank冲突、FIFO溢出和协议错误计数；
- 输出模式切换时未排空、格式与tile不匹配的独立错误计数；
- `abort`，用于取消当前批次并清除控制状态，数据RAM无需复位清零。

---

## 11. 调度与现有数据流的修改点

### 11.1 替换的软件模型

在当前`attention_top/sim/src/attention_main.cpp`中：

- 用真实Softmax RTL替换固定32 cycles／4行的`SoftmaxModel`；
- QKᵀ矩阵命令设置`cfg_result_fmt=RESULT_SOFTMAX_FX16`；
- Q／K／V和PV／O矩阵命令设置`cfg_result_fmt=RESULT_FP32`；
- 删除QK FP32 tile生成和FP32→Softmax定点的软件步骤；
- 删除`p_writer`所代表的P FP32共享SRAM写回；
- 删除`p_lo_quant`、`p_hi_quant`；
- 保留Q、K、V和O的外部量化路径；
- PV直接从Softmax写入的P Entry读取数据。

### 11.2 Bank调度保持原角色

| 阶段 | AB0 | AB1 |
| --- | --- | --- |
| QKᵀ | Softmax写P_lo | MXE读Q |
| QKᵀ结束／PV_lo前 | P_lo已就绪 | Q释放，可接P_hi |
| PV_lo | MXE读P_lo | Softmax写P_hi |
| PV_hi | 可准备后续数据 | MXE读P_hi |

### 11.3 共享SRAM与DMA

接入后应满足：

- S的共享SRAM读写流量为0；
- P的共享SRAM读写流量为0；
- P的外部量化请求数为0；
- P的DMA描述符数为0；
- 原P的400个量化请求全部取消；
- Q／K／V／O的原有共享SRAM和量化调度不变。

Softmax本身的性能不再受32 B/cycle共享SRAM仲裁影响，只受本地向量通路、目标复用Bank写端口和组级调度影响。

---

## 12. 数值、协议与异常处理

### 12.1 必须保持的数值规则

1. MXE输入Softmax的是未除以8的原始QK累加结果；FX16 Packer完成`/8`和定点缩放，禁止重复缩放。
2. QK通路只进行一次65-bit→FX16舍入，不得先形成FP32中间值。
3. `F_QK`、`F_EXP`、`F_PROB`和舍入／饱和规则必须与16位软件模型一致。
4. 每行独立求最大值，4行之间不得混用。
5. exp截断阈值、LUT索引和插值公式以16位软件模型为准，不直接照搬24-bit实现的位域。
6. 分母使用扩展位宽整数累加，保留范围检查。
7. 倒数和归一化保持软件模型规定的舍入方式。
8. 每个32元素Block独立选scale。
9. 零编码为`8'h80`，全零Block scale为127。
10. Q／K／V／PV／O的FP32输出数值行为不得因新增格式选择而改变。

### 12.2 建议错误码

| 错误 | 含义 |
| --- | --- |
| `ERR_QK_ACC_INVALID` | 65-bit累加结果带NaN或不可转换状态 |
| `ERR_QK_FX16_RANGE` | QK超出FX16表示范围 |
| `ERR_DENOM` | 分母或倒数异常 |
| `ERR_TILE_PROTOCOL` | tile列号、last或行组顺序错误 |
| `ERR_RESULT_FORMAT` | tile格式、命令格式或Softmax输入格式不一致 |
| `ERR_FORMAT_SWITCH` | 输出流水未排空时切换格式 |
| `ERR_S_FIFO` | S FIFO溢出／下溢 |
| `ERR_EXP_FIFO` | Exp FIFO溢出／下溢 |
| `ERR_BANK_OWNERSHIP` | 目标Bank正在被MXE读取 |
| `ERR_FILL_COLLISION` | Activation写入口冲突 |
| `ERR_TIMEOUT` | 组任务超时 |

出现数值错误时，至少应使对应行结果不可被PV消费；系统集成首版可以将整组标记失败并由软件终止本层计算。

---

## 13. 分阶段实施计划

### S0：冻结16位定点合同与双通路黄金模型

> 状态：**已完成，验收PASS**。交付目录为`softmax_desgin/`。冻结格式为QK SQ8.8、exp／概率UQ1.15，65-bit→QK直接转换为`RNE(acc×2^-27)`；25818个双通路打包向量、166行数值／协议用例、1250个S／Exp列向量对及100个Activation Entry均通过验收。详见`softmax_desgin/results/S0验收报告.md`。完整KWT-1精度仍在S4验证。

工作内容：

- 归档已验证的16位定点Softmax软件模型、输入向量和精度回归结果；
- 明确`F_QK`、`F_EXP`、`F_PROB`、内部扩展位宽、LUT、舍入和溢出规则；
- 从软件模型提取分组、列向量和Entry顺序；
- 增加65-bit→FX16直接打包模型，禁止中间经过FP32；
- 增加FP32／FX16两种MXE输出模式的软件适配；
- 生成S FIFO、Exp FIFO、概率和P Entry的独立黄金结果；
- 复用有效输入、错误／协议输入及真实99×99 QK向量，并补充格式切换和双舍入边界用例。

验收：

- 65-bit→FX16软件模型与已验证Softmax软件输入逐位一致；
- 16位向量模型与16位标量软件模型的code／scale逐位一致；
- FP32输出模式与原模型逐位一致；
- padding、最后3行和400 Block计数一致；
- 黄金值损坏测试能够被比较器检出；
- 所有定点格式参数形成可执行的常量配置，不留待RTL自行解释。

### S1：实现MXE输出选择、FX16 Packer与S Vector FIFO

> 状态：**已完成，验收PASS**。新增隔离RTL位于`softmax_desgin/rtl/`，未修改现有MXE或R9工程。FX16 25818个向量、FP32 tile 25818个原样通过向量均逐位一致；连续与随机停顿两种模式各完成25组、625个tile、1250个S向量对和25组4行最大值，失配为0。组credit、padding、格式切换和overflow负向测试通过，可综合RTL顶层`--Wall` lint无警告。详见`softmax_desgin/results/S1验收报告.md`；完整Softmax、DC和KWT-1精度尚未闭环。

工作内容：

- 实现矩阵命令级`cfg_result_fmt`锁存和输出drain检查；
- 实现`acc65_to_softmax_fx16`及4×4 FX16 tile打包；
- 保留现有FP32 Packer，并验证未选中通路的valid隔离；
- 实现2-entry FX16 tile FIFO；
- 实现4×4 tile到两拍列向量写入；
- 实现偶／奇列双Bank、FIFO指针和组credit；
- 实现4行最大值；
- 加入读写冲突、溢出、格式不一致和未读覆盖断言。

验收：

- QK模式只产生FX16 tile，不进入FP32 Packer；
- 其他矩阵模式输出与原FP32通路逐位一致；
- 连续25组、随机输出相位和组级停顿下无数据丢失；
- 65-bit→FX16 RTL与软件黄金逐位一致，范围错误可检出；
- 读回每个4行×2列向量与软件黄金一致；
- 第49个列向量对正确屏蔽padding列；
- 未排空切换格式能够被阻止或报错；
- 没有依赖RAM清零的初始化行为。

### S2：实现8路FX16 exp、倒数和归一化流水

> 当前验收状态：**功能PASS，原50拍稳态性能目标FAIL（2026-11-05，单倒数／128项配置）**。6个完整正向场景和负向黄金损坏检查通过；理想模式首个normalize＝105拍、FIFO峰值＝128项、exp stall＝87拍、首次stall＝378拍、makespan＝1475拍、最大组II＝55拍。55／56拍单次stall分别产生142／143拍exp反压，makespan＝1530／1531拍；持续模式总stall＝161拍、makespan＝1555拍、组II＝58拍；随机及复位场景分别为2586／2591拍。数值、数量、协议、溢出／下溢及复位检查均通过。实测记录见服务器`work/softmax_desgin/results/single_recip_s*_mode*.log`，对比分析见`softmax_desgin/results/Exp_FIFO深度stall与面积推演.md`。

工作内容：

- 按16位软件合同实现8路exp及LUT；
- 实现4行独立扩展位宽求和；
- 当前面积优先版本实现1组×4路倒数上下文及跨阶段复用控制；
- 实现128项、7 bit地址、逐地址释放的Exp FIFO和8路归一化；
- 实现双概率Block Buffer。

验收：

- 与16位软件模型逐行、逐Block逐位一致；
- exp和归一化阶段均达到8元素／cycle；
- 原目标为倒数延迟不破坏稳态50 cycles／group；当前单倒数实测55 cycles／group，明确判定未达标；
- 输入间歇、输出停顿和复位取消后无旧数据污染；
- 当前单倒数分别复现55／56拍单次normalize stall，实测142／143拍exp反压，且数据顺序和数值不变；双倒数基线的23／24／55／56拍结果仅用于历史对照；
- 复现持续每58拍停8拍，确认上游credit能够限制QK发射，不依赖128项FIFO无限吸收；
- 记录FIFO occupancy、首次反压、exp stall和组间隔，与stall模型同条件对照；
- 累加器、倒数和乘法中间位宽无溢出；
- 负向黄金损坏用例能够报错。

### S3：实现MXFP8量化与Entry直写

> 验收状态：**PASS（2026-11-04）**。32769个scale与557109个E4M3穷举向量失配为0；理想、三路并发及复位取消场景均输出100个Entry，P_lo／P_hi＝64／36，75个普通Block各16拍、25个末Block各2拍，真实Activation Buffer读回逐位一致。活跃Bank冲突写入次数为0，黄金损坏可检出，可综合RTL `--Wall` lint无警告。详见`softmax_desgin/results/S3验收报告.md`和`s3_acceptance.json`。

工作内容：

- 按FX16概率格式实现8路E4M3编码；
- 实现4行独立scale选择；
- 实现末Block两拍后提前冲刷；
- 形成1024-bit data＋32-bit scale；
- 接入Activation Fill Arbiter和非活跃Bank检查。

验收：

- 每组输出4个Entry，顺序为kb0、kb1、kb2、kb3；
- 25组共100个Entry，P_lo 64个、P_hi 36个；
- 最后一组自动补齐第4行；
- Activation Bank读回与16位软件打包结果逐位一致；
- 无额外16块重排缓存，无P共享SRAM流量，无P外部量化请求。

### S4：接入完整单层Attention

> 当前单倒数＋128项S FIFO验收状态：**数值／接口PASS，最终核心周期与150项一致，原双倒数性能门限FAIL（2026-11-05）**。真实单层RTL核心周期为6758拍，较双倒数基线6638拍增加120拍（1.81%），但仍较R9的8032拍减少1274拍；MXE发射率77.685706%，Group II＝55，QK credit stall＝51，P共享SRAM流量为0 B。QK结束为6646拍，比150项S FIFO版本晚22拍；P_lo／P_hi就绪仍分别为6396／6891拍，PV_lo结束仍为7930拍，故最终周期没有增加。最终输出DMA读回逐位正确，100个P Entry与150项及双倒数基线逐字节一致，PV相对FP32的L2误差保持0.02230712128。FAIL来自原测试中的`softmax_credit_stalls==0`和`maxGroupII<=50`两项性能条件，未修改门限。详见`attention_top/sim/results/sfifo128_attention_results.json`。
>
> 双倒数性能基线：核心周期6638拍，较R9减少1394拍；MXE发射率79.09008738%，Group II＝50，QK credit stall＝0。100个P Entry全部提前写入AB0，PV_hi从Entry 64开始读取，避免覆盖QK后半段仍占用的AB1。4445条KWT-1全网bit-exact软件回归Top-1＝97.84026997%，相对E0下降0.08998875个百分点，满足2个百分点要求。详见`softmax_desgin/results/S4验收报告.md`和`s4_acceptance.json`。该全网精度结果属于相同数值通路；本次单倒数仅改变调度且P Entry完全一致，未重复运行全网回归。上述结果均不包含完整12层硬件RTL。

工作内容：

- 用真实RTL替换固定32拍Softmax模型；
- 按矩阵类型配置FP32／FX16输出模式；
- 删除QK FP32中间表示、P FP32写回和P量化调度；
- 将QK组发射与Softmax credit连接；
- 运行Q／K／V、QKᵀ、Softmax、PV完整数据流；
- 统计MXE发射率、共享SRAM带宽、各阶段stall和完成时间。

验收：

- QKᵀ理想调度下Softmax导致的MXE stall为0；
- 稳态Group II≤50 cycles；
- P_lo在QKᵀ结束前就绪，P_hi在PV_lo结束前就绪；
- Q／K／V／O输出与FP32模式参考一致；
- 最终P／PV与16位软件模型一致，并重新记录相对FP32误差；
- 完整KWT-1精度回归满足赛题要求；
- 总周期不劣于当前8032-cycle系统基线，并单独列出消除QK FP32转换和P量化后的收益。

### S5：SMIC40 DC与PPA复核

> 当前结果：**单倒数＋128项S FIFO同约束DC已完成，面积对比通过；完整时序签核和功耗验收未完成。** `run_20261105_174306`总单元面积0.292587 mm²，较单倒数／150项S FIFO的0.335303 mm²减少12.74%，较最初双倒数基线累计减少16.75%。S FIFO宏由16减至8个，总宏数由24减至16个，宏面积减少38822.132813 μm²；标准单元面积额外减少3893.920816 μm²。150 MHz主时钟WNS／TNS为0，关键路径64级、约6.57 ns，hold无违例。仍有`u_output_select`一个`max_transition` net约0.01 ns违例，以及既有SRAM `create_generated_clock` UID-259错误；因此不能宣称完整SRAM时序签核通过。尚未使用真实波形或SAIF完成功耗评估。

工作内容：

- 对FX16 Packer、Softmax独立顶层和集成顶层分别综合；
- 同时覆盖FP32／FX16输出选择和两种模式的有效切换；
- 使用与当前系统一致的150 MHz、I/O delay、transition、load和uncertainty；
- 检查TP SRAM反相写时钟；
- 分别报告FP32 Packer、FX16 Packer、输出mux、算术逻辑、寄存器、S／Exp Buffer和输出FIFO面积；
- 评估8路exp、8路归一化乘法、8路编码器和输出选择的关键路径；
- 使用真实波形或SAIF补充功耗评估，区分两种模式的有效功耗。

验收：

- 目标工艺角下WNS≥0；
- 无未约束时钟和SRAM跨端口检查遗漏；
- 新增输出选择不破坏原FP32模式时序；
- 若时序不收敛，优先增加算术内部流水，不降低8元素／cycle稳态吞吐；
- 若面积超限，再比较倒数Bank数量、Exp FIFO物理深度和SRAM宏方案，不能先牺牲数值正确性；
- 不直接沿用65-bit→24-bit Q16隔离模块的旧PPA结果作为本版本结论。

---

## 14. 最终验收指标

| 类别 | 指标 | 通过条件 |
| --- | --- | --- |
| 数值 | 65-bit→FX16 | 与16位软件模型逐位一致，仅一次舍入 |
| 数值 | Softmax有效输入code／scale | 与16位软件模型逐位一致 |
| 数值 | FP32输出模式 | 与原FP32通路逐位一致 |
| 数值 | 零和padding | `8'h80`，全零scale＝127 |
| 数值 | 完整单层P／PV误差 | 重新测量并记录 |
| 数值 | 完整KWT-1精度 | 满足赛题精度下降要求 |
| 功能 | P Entry数量 | 100 |
| 功能 | P Block数量 | 396有效＋4 padding |
| 功能 | 最后一组 | 3有效行＋1零行 |
| 功能 | 输出格式选择 | QK走FX16，其他矩阵走FP32，无串通路 |
| 功能 | 格式切换 | 排空后切换，未排空切换可检出 |
| 吞吐 | 稳态组间隔 | ≤50 cycles |
| 吞吐 | 向量算术 | 8元素／cycle |
| 调度 | Softmax导致QK停顿 | 理想调度下为0 |
| 调度 | P_lo／P_hi | 均不成为新增关键等待 |
| SRAM | S／P共享SRAM流量 | 0 B |
| Buffer | S Vector FIFO | 当前128项＝2组＋28项余量；数据地址2048 B，含metadata共2368 B；真实单层总周期不增加 |
| Buffer | Exp FIFO | 逻辑128项、逐地址释放；23拍单次stall无exp反压，24拍边界可检出；完整单层周期不增加 |
| Buffer | 持续服务缺口 | 上游credit限制发射，FIFO无溢出／覆盖，组间隔与stall模型一致 |
| Buffer | 概率Block Buffer | 512 B |
| 量化器 | P外部量化请求 | 0 |
| 安全 | FIFO／Bank／格式冲突 | 0，且负向测试可检出 |
| 时序 | 150 MHz DC | 统一约束下WNS≥0 |
| 系统 | 完整单层周期 | 不劣于8032-cycle基线，并报告实测值 |

---

## 15. 主要风险与备选方案

### 风险一：16位定点格式定义不完整

处理原则：

- S0必须从已验证软件模型提取精确格式，不把“16位定点”简单解释为16个小数位；
- 概率1.0、负数QK、exp零值和饱和行为必须有定向向量；
- 格式未冻结前不开始算术RTL。

### 风险二：FX16与原24-bit参考核心不再逐位一致

处理原则：

- 新RTL只与16位软件黄金模型做逐位验收；
- 原参考核心和FP32结果用于误差分析，不作为bit-exact目标；
- 完整单层和完整KWT-1重新回归，不能沿用旧精度结论。

### 风险三：输出格式选择引入串数据或模式切换竞争

处理原则：

- 格式随矩阵命令锁存；
- 两种打包器使用独立valid，输出带格式标签；
- 只有`output_drain_done`后才允许切换；
- 对QK和其他矩阵交替执行做连续回归。

### 风险四：8路exp和归一化乘法面积、时序压力较大

处理原则：

- 先对算术内部做流水；
- 保持每拍8元素的II=1；
- 利用16位数据缩减乘法器和Buffer宽度，但不擅自减少内部保护位；
- 不把降低向量宽度作为首选。

### 风险五：倒数单元面积与持续吞吐的权衡

当前实测与备选：

- 单组4路迭代倒数：总面积减少4.59%，但组间隔实测增至55拍，完整单层增加120拍，未通过原S4性能门限；
- 双组4路迭代倒数：保持6638拍、50拍Group II和0个QK credit stall，是性能优先基线；
- 流水倒数：可能兼顾面积与吞吐，但设计和验证复杂度更高，不能在未实现前宣称收益；
- 任何替代算法必须与16位软件模型逐位一致，或重新完成完整精度评估。

### 风险六：Exp FIFO物理宏深度浪费或持续服务缺口

处理原则：

- 理想逐地址释放峰值为105项，当前基线逻辑深度冻结为128项，保留23项突发余量；
- 128项使用8个宏、约0.038822 mm²；完整单层周期与160项一致，DC实测Softmax总面积下降11.21%；
- 若后续要求单次55拍反压期间exp完全不停车，应重新选择160项或提高下游服务能力；持续服务缺口不能通过增加FIFO消除；
- 若normalize长期吞吐不足，增加FIFO只能推迟反压，必须由组级credit限制QK发射或提高下游吞吐；
- 以实际宏面积、真实stall波形和组间隔为准，不以逻辑字节数或单次无stall仿真单独决策。

### 风险七：复用Buffer没有完整ready握手

处理原则：

- 使用组级credit和输出entry FIFO；
- 目标Bank在组命令阶段即完成所有权检查；
- 禁止依赖“发生碰撞后再stall MXE输出”的不可实现假设。

### 风险八：向量求和或padding改变数值结果

处理原则：

- 所有padding在算术阶段屏蔽；
- 整数求和位宽足够并加入溢出断言；
- 16位标量软件、16位向量RTL和完整单层使用同一组输入做三级对拍。

---

## 16. 建议交付目录

后续实施时建议新建独立目录，不覆盖参考包：

```text
softmax_vector/
├── rtl/
│   ├── mxe_result_output_select.sv
│   ├── acc65_to_softmax_fx16.sv
│   ├── attention_softmax_vector_top.sv
│   ├── qk_fx16_tile_vector_adapter.sv
│   ├── softmax_vector_fifo.sv
│   ├── softmax_exp_vector.sv
│   ├── softmax_recip_bank.sv
│   ├── softmax_norm_vector.sv
│   └── softmax_p_entry_pack.sv
├── reference/
│   ├── 16位定点软件黄金模型及格式配置
│   └── 原有参考核心的只读拷贝或明确文件清单
├── sim/
│   ├── tb_acc65_to_softmax_fx16.sv
│   ├── tb_mxe_result_output_select.sv
│   ├── tb_vector_fifo.sv
│   ├── tb_softmax_vector.sv
│   └── tb_attention_integration.cpp
├── vectors/
├── results/
├── constraints/
├── docs/
└── filelists/
```

参考包`softmax_sm99_h8_w128_20261102/`保留为独立、只读的算法基准，不直接修改。

---

## 17. 推荐实施结论

推荐采用以下基线方案：

1. **Softmax全面采用16位定点级间数据格式**，内部求和、倒数和乘法保留必要扩展位宽；
2. MXE增加**65-bit累加结果输出选择**：QKᵀ走Softmax FX16 Packer，其他矩阵走现有FP32 Packer；
3. QK采用65-bit→FX16直接缩放和单次RNE，不经过FP32中间表示；
4. `F_QK`、`F_EXP`、`F_PROB`及舍入／溢出规则以已验证16位软件模型为准，在S0冻结；
5. 4行×2列／cycle的向量Softmax；
6. 当前S Vector FIFO冻结为128项、偶／奇列双Bank，每Bank为128×64 bit，即2组＋28项余量；数据地址2048 B、metadata 320 B，共8个RAMTP128X16宏；真实单层总周期保持6758拍；
7. Exp Vector FIFO保持128个列向量对、逐地址释放和8个RAMTP128X16宏；105项峰值＋23项余量仅属于双倒数基线，当前单倒数理想流量会打满128项并产生87拍exp反压；
8. 当前保留1组×4路倒数，配合128项S FIFO后总面积0.292587 mm²、核心6758拍；相对最初双倒数／150项S FIFO基线0.351444 mm²累计减少16.75%，但仍未通过原双倒数S4性能门限；
9. 概率采用双Block Buffer，共512 B；
10. 最后一个3元素Block提前冲刷；
11. P直接输出1024-bit data＋32-bit scale Entry；
12. P_lo／P_hi直接写Activation非活跃Bank；
13. 新RTL与16位软件模型逐位验收，同时保证FP32输出模式回归不变；
14. 先完成数值、格式选择和Buffer协议验证，再接入完整单层并做150 MHz DC。

该方案消除了QK通路中的FP32中间转换和双舍入，同时保留其他矩阵所需的FP32输出能力。它比原24-bit方案进一步降低Softmax本地存储和向量读写位宽，是后续RTL实现和系统联调的推荐基线。
