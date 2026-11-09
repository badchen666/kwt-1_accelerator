# LayerNorm 算子与 KWT-1 单 Encoder 后段数据流设计计划

**状态：E0、E1 已完成并验收；下一步为 E2 共享 VXE LayerNorm 与 Entry 暂存集成**  
**范围：从 QKᵀ 注意力评分输出开始，覆盖 Softmax、PV、输出投影、两次 bias＋残差＋LayerNorm、FFN1、GELU、FFN2，以及与下一层 Q／K／V 的衔接**  
**目标工艺与频率：SMIC40，150 MHz；最终结论以统一顶层 DC 和真实 RTL 回归为准**

---

## 1. 设计目标

1. 保持当前已验证的 QKᵀ→FX16 Softmax→MXFP8 P 数值通路，不在本计划中重写 Softmax 算术。
2. 复用已通过的 `LN64-FX16-S11-G13-R10-v1` 整数合同和 LayerNorm 数值核心，完成共享 S Vector FIFO、行工作区、signed MXFP8 Packer 和系统控制集成。
3. 让 bias、残差加法、LayerNorm、GELU 和量化尽可能与 MXE 重叠，但不把“模块同时有 valid”误记为“延迟已经完全隐藏”。
4. 在只有一套 MXE 的条件下，按四行组建立真实数据就绪关系，使：
   - Softmax 主要隐藏在 QKᵀ 期间；
   - LN1 主要隐藏在输出投影和 FFN1 期间；
   - GELU 与 G 的量化主要隐藏在 FFN1 期间；
   - LN2 主要隐藏在 FFN2 和下一层 Q／K／V 期间。
5. 优先复用现有两个 Activation Bank、两个 Weight Bank 和 512 KiB 共享 SRAM，不为完整的 `99×256` 中间矩阵新增专用大 SRAM 宏。
6. 以完整 Encoder 周期、MXE 发射率、共享 SRAM 带宽、完整面积和全网 Top-1 共同选择最终配置，而不是只优化单个算子。

## 2. 当前基线与不能直接外推的结论

### 2.1 已有可复用成果

| 项目 | 当前证据 | 本计划如何使用 |
|---|---|---|
| Attention 核心 RTL | 当前实测 6758 cycles，150 MHz 为 45.0533 μs；MXE 发射 5250 cycles | 作为完整 Encoder 的前半段实测基线 |
| Softmax | FX16、单套 4 路倒数、128 项 S FIFO、128 项 Exp FIFO；100 个 P Entry 直写 AB0 | 保持数值核心，复用其 S FIFO 和 Entry 通路 |
| LayerNorm 软件精度 | 4445 条 validation 为 4349／4445；新增 LN 损失 0.0 pp，整网相对 E0 损失 0.08998875 pp | 保持冻结整数合同，不重新选择 Q 格式 |
| LayerNorm 数值核心 RTL | 151 组、4704 个 Y pair、原位读回及 2096 次反压检查均 0 失配 | 接入共享物理存储和系统流水，不改变已验证算术 |
| LayerNorm 局部 DC | rsqrt 桩局部核心在 150 MHz 下 WNS／TNS＝0，cell area 约 0.117377 mm² | 仅作局部数据通路依据，不能当作完整 LN 面积 |
| FP32 bias／残差加法 | `FADD-F32-RNE-GRS3-v0` 已有数值与单元 RTL 证据 | 复用“先 bias、再 residual，各一次 FP32 RNE”的数值合同 |
| GELU | `GELU-F32-Q16-LUT512-Q20-v0` 已有数值、全网精度和标量元素 RTL 证据 | 复用 LUT、插值、RNE 和 FP32 输入输出合同，重新做向量流水 |

### 2.2 必须保留的验收边界

1. 当前 LayerNorm 完整精确 rsqrt 尚未完成完整 DC，0.117377 mm² 不包含真实 rsqrt。
2. 旧 FP32 加法器无停顿最短输入间隔为 6 拍，旧 GELU 为单元素、4 拍延迟且最短输入间隔 5 拍；它们不能直接承接 MXE 平均约 8 元素／cycle 的输出。
3. 旧 `encoder_post99` 的串行周期不能用于本计划性能估算；本计划只复用其数值规则，不复用其串行吞吐结构。
4. 当前 6758 cycles 只覆盖 Q／K／V、QKᵀ、Softmax 和 PV，不包含输出投影、残差、LayerNorm、FFN 或 GELU。
5. 本计划中的周期目标均为设计门槛或分析估算，不是已经测得的完整 Encoder RTL 结果。

## 3. 冻结的模型流程与矩阵规模

KWT-1 使用 PostNorm：

```text
S  = QKᵀ / 8
P  = Softmax(S)
A  = PV
Y  = AWc + bc
X1 = LN1(X + Y)

H  = X1W1 + b1
G  = GELU(H)
Z  = GW2 + b2
X' = LN2(X1 + Z)
```

其中残差 1 使用注意力子层输入 `X`，残差 2 使用 FFN 输入 `X1`，不能错用成 `X`。

| 运算 | M×N×K | MXE 理想发射周期 |
|---|---|---:|
| QKᵀ | 99×99×64 | 1250 |
| PV | 99×64×99 | 1600 |
| 输出投影 Wc | 99×64×64 | 800 |
| FFN1 | 99×256×64 | 3200 |
| FFN2 | 99×64×256 | 3200 |

计算公式：

```text
ceil(M/4) × ceil(N/4) × ceil(K/32)
```

因此：

- QKᵀ 之后的 MXE 纯计算下限为 `1600＋800＋3200＋3200＝8800 cycles`。
- 完整单层 Encoder 的 MXE 纯计算下限为 `12450 cycles`，即 83.0 μs@150 MHz。
- 上述下限不包含任何量化、等待、权重装载、非线性尾延迟或 SRAM 冲突。

## 4. 总体微架构

```text
                         一套 4×4-lane MXE
                                │
             ┌──────────────────┼────────────────────┐
             │                  │                    │
          QKᵀ ACC65         普通 GEMM FP32       FFN1 FP32
             │                  │                    │
       SQ8.8 Packer       bias／bias＋残差       8 路 bias＋GELU
             │              8 路 II=1 流水          8 路 II=1 流水
             ▼                  │                    │
       现有 FX16 Softmax        ▼                    ▼
             │             R1／R2：S16.F11      GELU 本地双 Block Buffer
             │             写入共享 SRAM        1024 B，保持 FP32 数值
             ▼                  │                    │
       P 直写 Activation        ▼                    ▼
       非活跃 Bank         LN 输入 DMA          共享 8 路 signed MXFP8
                            16 B/cycle          编码与 Entry 服务
                                │                    │
                     复用 S FIFO＋512 B 行工作区      │
                                │                    │
                     在线 ΣX／ΣX²→两拍方差修正         │
                     →串行 rsqrt→两级归一化仿射         │
                                │                    │
                                └──────────┬─────────┘
                                           ▼
                         LN MXFP8 Entry 暂存共享 SRAM
                         LN 输出 FX16 残差副本写共享 SRAM
                                           │
                         按四行组 DMA 到 Activation Bank
                                           ▼
                              后续 Wc／FFN／下一层 QKV
```

### 4.1 关键取舍：LN 输出先经过共享 SRAM Entry 区

本计划基线不让 LN Packer 直接写 Activation Bank，而是：

```text
LN → MXFP8 Entry 暂存共享 SRAM → 按四行组 DMA → 非活跃 Activation Bank
```

原因是 LN1 与 FFN1 需要并行追赶。如果 LN 直接向同一个 Activation Bank 写后续行组，而 FFN 正在读取该 Bank，会违反当前单端口限制。共享 SRAM Entry 区把“数值生产”和“Bank 所有权”解耦，可用少量流量换取更简单的调度和更高的重叠度。

每个四行组的 LN 输出只有 `2 Entry＝264 B`，32 B/cycle 下理论搬运约 9 cycles，能够被后续矩阵计算隐藏。只有在实测证明该中转成为关键路径后，才评估 LN→Activation 直写或第三 Bank。

## 5. 调度粒度：描述符批量与数据就绪粒度分离

定义一个四行组：

```text
4 行×64 维×16 bit＝32 个 S FIFO Entries
LN 输出：4 行×64 维 MXFP8＝2 个 Activation Entries
99 行＝25 组，最后一组只有 3 个有效行
```

采用两级粒度：

- **描述符批量：8 个四行组**，减少 NICE doorbell、描述符和固件切换；25 组按 `8／8／8／1` 组织。
- **数据就绪与 Bank 所有权：1 个四行组**，每完成一组就设置 `vector_ready[group]`，允许后续矩阵追赶，不等整个描述符批次结束。

这样既保留较少控制命令，又避免 8 组粗粒度屏障造成额外等待。Bank 交替仍按单个四行组执行，而不是让 8 组数据共同占用一个 Bank 后才允许读取。

## 6. 注意力评分后的完整数据流

### 6.1 阶段 A：QKᵀ→Softmax→P

保持当前真实 RTL 通路：

```text
QKᵀ ACC65 → SQ8.8 → S Vector FIFO → FX16 Softmax
→ 本地 P scale／E4M3 → 100 Entries 写 AB0
```

要求：

1. 不改变当前 P Entry 内容、地址和数值顺序。
2. 保留当前单倒数面积优先配置，不因完整 Encoder 集成自动恢复双倒数。
3. 当前最大 Group II＝55、QK credit stall＝51 是已知状态；完整 Encoder 优化不能把这些计数隐藏在更长的总周期中而不报告。

### 6.2 阶段 B：PV→A 量化→输出投影准备

基线保留当前 PV FP32 写回和通用量化器，降低一次性改变过多数值边界的风险：

1. `PV_lo` 为 64 行，`PV_hi` 为 35 行。
2. A_lo 在 PV_hi 期间量化并写入 AB1；A_hi 在 PV 结束后完成量化。
3. A 共 50 个有效 MXFP8 Entry，供 Wc 使用。
4. PV 期间预取 W1；PV 完成后释放 V Weight Bank，再利用 A_hi 量化尾部装载 Wc。

A_lo 有 128 个 FP32 Block，理论量化约 512 cycles，可主要隐藏在 PV_hi 的 576 个 MXE 发射周期中。A_hi 有 70 个 Block，理论尾部约 280 cycles；该数值仍需代入真实 SRAM 仲裁复测。

`ACC65→定点→MXFP8` 的 PV 直写通路只作为后续可选优化，必须独立证明 E4M3 code、scale、全网精度和时序，不作为第一版集成前提。

### 6.3 阶段 C：Wc＋bias＋残差 1→R1

Wc 输出不经过完整 `99×64` FP32 共享 SRAM 副本，而是进入 8 路向量后处理：

```text
Wc FP32 tile
 → RNE_FP32(Y＋bc)
 → RNE_FP32(上一步＋X)
 → 转换为 LN 输入 S16.F11
 → R1 写入共享 SRAM postadd_fx16_buf
```

约束：

1. 两次 FP32 加法的顺序与已验证 `FADD` 合同一致，不能擅自改成三次相加后统一舍入。
2. LN 输出后的残差流天然是 S16.F11，后续层可用 FX16 保存并无损转换为 FP32 参与残差加法。
3. 第 0 层的外部输入若保留 FP32 残差格式，需要单独设置 `residual_fmt=FP32`；不能为了统一带宽而静默多量化一次。
4. R1 使用共享 SRAM 解耦，Wc 不因 LN rsqrt 较慢而被 S FIFO credit 长时间反压。
5. 向量加法目标为 8 路 II=1；旧串行 FP32 加法器只能作为数值和算术单元参考。

### 6.4 阶段 D：LN1 与 FFN1 按四行组追赶

Wc 产生一个完整 R1 四行组后，LN1 即可启动。LN1 输出同时形成：

- `X1_fx16`：写入残差流 Buffer，供 LN2 使用；
- `X1_mxfp8`：每四行组 2 Entries，写入共享 SRAM `ln_mxfp8_buf`。

FFN1 不必等 LN1 全部 25 组完成：

```text
LN1 group g 完成
 → vector_ready[g]
 → DMA 将 2 Entries 装载到 AB[g mod 2]
 → FFN1 group g 发射
 → FFN1 group g 完成后释放该 Bank，供 group g+2 使用
```

单个 FFN1 四行组需要 `64×2＝128` 个 MXE 发射周期，当前 LN 正常组实测约 157～183 cycles，因此 FFN1 能追上 LN1，随后由 LN1 决定稳态节奏。DMA 约 9 cycles／组应计入 ready 到发射的延迟。

该结构避免以下错误结论：

- 错误：Wc 的 800 cycles 足以完全隐藏整个 LN1。
- 正确：当前 LN1 的 25 组服务需求约为 `25×157～25×183＝3925～4575 cycles`，必须继续与 FFN1 的 3200 cycles 重叠。

### 6.5 阶段 E：FFN1＋bias＋GELU→G MXFP8

FFN1 每四行组输出 `4×256` 元素，平均约 8 元素／cycle。为不让 GELU 反压 MXE，基线采用：

1. 8 路 FP32 bias 加法，II=1。
2. 8 路 GELU512 向量流水，II=1；LUT 系数、Q16 输入转换、Q20 插值、RNE 和 FP32 输出保持现有合同。
3. GELU 输出先进入独立的 `2×4×32×FP32＝1024 B` 双 Block Buffer，取得完整 32 元素 Block 的 max-abs 后再量化。
4. G 按 K=256 方向量化，每四行组形成 8 个 MXFP8 Entry，写入共享 SRAM `g_mxfp8_buf`；完整 99 行共 200 Entries。
5. 不把 GELU 输出提前转成 S16.F11，除非另开数值实验并重新通过全网回归。

GELU 与 LN1 在 FFN1 追赶期间会并行产生数据。二者可以共享 8 路 E4M3／Entry 执行器，但必须采用 pair／Block 级仲裁和独立上下文，不能使用一个无法保存两组状态的单一 mode 寄存器。

按当前最慢 LN 组估算，每个 183-cycle 间隔内：

```text
FFN1 GELU 量化需求：128 cycles
LN 归一化输出需求：   32 cycles
合计：               160 cycles < 183 cycles
```

因此共享一套 8 路编码执行器有理论可行性。对于 157-cycle LN 组，余量不足 3 cycles，必须由双 Block Buffer 和后续空闲拍吸收；最终需以真实 stall 波形验收。若共享仲裁导致持续反压，再比较增加独立 GELU 编码器的面积与收益。

### 6.6 阶段 F：FFN2＋bias＋残差 2→LN2

G 分为两部分。E0 已根据真实 Bank 占用修正原映射：FFN1 最后 group 24 使用 AB0，而 group 23 完成后 AB1 已释放，因此 G_lo 必须先装入 AB1：

| 数据 | 行数 | Entry 数 | 目标 Bank |
|---|---:|---:|---|
| G_lo | 64 | 128 | AB1 |
| G_hi | 35 | 72 | AB0 |

执行方式：

1. FFN1 的 group 23 完成并释放 AB1 后提前装载 G_lo；FFN2_lo 执行期间读取 AB1。
2. FFN2_lo 的 2048 个 MXE 发射周期内，将 G_hi 装载到 AB0。
3. FFN2_hi 读取 AB0，共 1152 个 MXE 发射周期。
4. FFN2 输出执行与 Wc 相同的 8 路后处理，但残差输入改为 X1：
   `RNE_FP32(RNE_FP32(Z＋b2)＋X1)`。
5. R2 转为 S16.F11 后复用 `postadd_fx16_buf`，LN2 输出 X′ 的 FX16 残差副本和 MXFP8 Entries。

G_hi 为 `72×132＝9504 B`，32 B/cycle 下理论搬运 297 cycles；若只为它保留 16 B/cycle，则需 594 cycles。FFN2 每组 128 拍只输出 256 个元素，因此 FX16 残差读和 R2 写的平均带宽均为 4 B/cycle，不能按 Wc 的 16 B/cycle 计算。LN 每组只有 32 个输入读取拍，后台 DMA 必须使用 LN 的非输入窗口做 work-conserving 搬运。E0 保守场景中 G_hi 在 FFN2 启动后 377 cycles 就绪，比 FFN2_lo 完成早 1671 cycles。

### 6.7 阶段 G：LN2 与下一层 Q／K／V 重叠

FFN2 计算期间，LN2 按四行组处理 R2，X′ MXFP8 Entries 暂存共享 SRAM。随后：

1. FFN2_lo 完成并释放 AB1 后，将已就绪的 X′_lo 行组流式装载到 AB1。
2. FFN2_hi 完成并释放 AB0 后，将已就绪的 X′_hi 行组流式装载到 AB0；不得等待整个 hi 半部全部完成才启动 DMA。
3. 下一层先执行 Q／K／V 的 lo 行组，同时 LN2 和 DMA 继续准备 hi 行组。
4. 只有 `vector_ready[group]`、目标 Bank 已装载且对应 MXFP8 Entry 完整时，下一层才允许发射。
5. 下一层 QKV 不得在 FFN2 最后一个计算拍同时启动；G_lo 的 Bank 所有权则在 FFN2_lo 最后一个读命令接受后释放。

独立测量一个 Encoder 时，最后一次 LN2 的尾部会暴露；在连续 12 层运行中，该尾部应主要由下一层 Q／K／V 的 lo 计算隐藏。报告必须同时给出“单层含末尾 drain”和“多层稳态”两个口径。E0 的简化跨层模型中 X′_hi 比下一层 V_lo 完成早 16 cycles，`nextq_wait_hi=0`，但仍需 E5 RTL 验证。

## 7. Weight／Activation Bank 所有权计划

### 7.1 Weight Bank

Wc 为 32 Entries，W1 和 W2 均为 128 Entries，恰好各占一个 Weight Bank。

| 阶段 | WB0 | WB1 |
|---|---|---|
| PV | V；完成后释放 | 预取 W1 |
| A_hi 量化尾部 | 装载 Wc | 保持 W1 |
| Wc | 读取 Wc | 保持 W1 |
| FFN1 | 预取 W2 | 读取 W1 |
| FFN2 | 读取 W2 | 预取下一层 Wq |

W1／W2 的 128 Entries 是满 Bank 使用，地址必须为 0…127，不能假定还有额外预取余量。

### 7.2 Activation Bank

| 阶段 | AB0 | AB1 |
|---|---|---|
| PV | 读取 P | 写入／保持 A |
| Wc | 空闲或 LN 临时调度，基线不直写 LN | 读取 A |
| FFN1 | DMA 装载偶数 X1 行组，随后由 MXE 读取 | DMA 装载奇数 X1 行组，随后由 MXE 读取 |
| FFN1 末尾预取 | 保持并读取最后 group 24 | group 23 释放后由 DMA 装载 G_lo |
| FFN2_lo | DMA 装载 G_hi | 读取 G_lo |
| FFN2_hi | 读取 G_hi | 按行组流式装载 X′_lo |
| 下一层 QKV_lo | 按行组流式装载 X′_hi | 读取 X′_lo |
| 下一层 QKV_hi | 读取 X′_hi | 保持／释放 X′_lo |

硬约束：

1. 同一 Bank 同拍只能读或写，任何“并行”描述都不能绕过这一限制。
2. LN／GELU 基线先写共享 SRAM，Activation Bank 只由 DMA Fill Arbiter 写入，减少多生产者冲突。
3. `vector_ready` 只表示数值完成；还必须另有 `bank_ready`，二者不能合并成一个模糊标志。
4. 每个 Bank 的释放以最后一个相关 MXE 读命令实际接受为准，不以矩阵命令理论上结束为准。

## 8. 共享 SRAM 数据区与带宽预算

### 8.1 逻辑数据区

| 区域 | 容量 | 用途与生命周期 |
|---|---:|---|
| `residual_fx16[2]` | `2×12672＝25344 B` | X／X1／X′ 残差流双缓冲；第 0 层 FP32 输入另设或复用 A 区 |
| `postadd_fx16_buf` | 12672 B | R1／R2 分时复用，隔离 MXE 与慢速 LN |
| `ln_mxfp8_buf` | 6600 B | LN1／LN2 的 50 Entries 分时复用 |
| `g_mxfp8_buf` | 200×132＝26400 B | 完整 G，按 G_lo／G_hi 装载 |
| `a_fp32_buf` | 25344 B | 当前 PV FP32 基线；A 量化完成后可与其他后段区域覆盖复用 |

不叠加可覆盖生命周期时，后段新增逻辑区域的保守峰值约为：

```text
25344＋12672＋6600＋26400＝71016 B，约 69.36 KiB
```

这些区域放在已有 512 KiB 共享 SRAM 中，不新增对应容量的专用 SRAM 宏。最终地址图必须做生命周期覆盖检查，禁止仅凭总容量充足就忽略同 Bank 冲突。

### 8.2 读带宽不变量

1. 稳态 FX16 残差流读取最高约 16 B/cycle。
2. LN 的 R1／R2 输入在 32 个数据拍内需要 16 B/cycle，其余 rsqrt 和控制周期可释放读带宽。
3. 后台 G／LN Entry／Weight DMA 使用剩余读带宽，必须 work-conserving，但不能抢占已经承诺给当前 MXE 输出的残差流。
4. 第 0 层 FP32 残差读取可能占满 32 B/cycle，应单独调度，不能套用后续层 FX16 残差结论。
5. 每个阶段记录 `residual_read`、`ln_read`、`weight_read`、`entry_read`、`quant_read` 的授权与拒绝周期，防止只在总量上满足、关键拍却持续饿死。

### 8.3 写带宽不变量

1. R1／R2 的 FX16 写回最高约 16 B/cycle。
2. G MXFP8 在 FFN1 连续输出时平均约 8.25 B/cycle。
3. LN 的 FX16 残差副本与 MXFP8 Entry 是低频写流量，但必须在同一个 32 B/cycle 写仲裁器中计入。
4. 任何后台日志、调试读回和 Generic DMA 不得占用核心验收未计入的隐藏端口。

## 9. LayerNorm 算子实施计划

### L0：冻结系统集成合同

**工作：**

- 保持 X／Y＝S16.F11、G／B＝S16.F13、N＝S16.F12、R＝U16.F10。
- 保持在线 `SUM_X／SUM_X2`、每行两拍方差修正、S40 中间值、精确 rsqrt 和两级 II=1 归一化／仿射。
- 冻结 bias→residual→S16.F11 的输入边界、FX16 残差副本、MXFP8 Entry 暂存格式和错误传播。
- 冻结 `vector_ready／bank_ready／group_done／drain_done` 语义。

**验收：**接口表、地址图、数值合同和异常表评审通过；不得修改现有 151 组 golden 的数值期望。

### L1：参数化共享 S FIFO 与行工作区

**工作：**

- Softmax 每组 50 Entries、last=49；LayerNorm 每组 32 Entries、last=31。
- 复用 128 项 S FIFO RAM、输入 Tile 缓冲、输出预取和 credit 机制。
- 将概率双 Buffer 的 512 B 重组为 LN 的 Bank0 前 32 维、Bank1 后 32 维。
- 保留原位 Y 覆盖，不增加输出副本。

**验收：**连续 25 组、末三行、credit 满／空、同步 RAM 一拍延迟和连续反压；无覆盖、重复、错位。

### L2：接入现有 LN 数值核心与 signed MXFP8 Packer

**工作：**

- 接入参数装载、四行组命令、max-abs、动态 E8M0 scale 和有符号 E4M3 RNE。
- 每个四行组输出 2 Entries，地址为 `row_group×2＋block_index`，99 行共 50 Entries。
- 无效行使用项目零码 `0x80`、scale 127。
- 输出 FX16 残差副本和 MXFP8 Entry，二者必须来自同一个已验收 Y。

**验收：**原有 151 组逐位回归继续保持 0 失配；新增 50 Entries 的 data／scale／address／last 全部逐位一致。

### L3：模式控制与并行上下文

**工作：**

- Softmax 与 LayerNorm 切换前完整 drain。
- LN 与 GELU 并行时分别保存行组、Block、max-abs 和 Entry 上下文。
- 共享 E4M3 执行器采用可重现的优先级：优先保证将阻塞 MXE 的流，另一流使用空闲拍。
- 增加 `WAIT_RSQRT／WAIT_INPUT／WAIT_PACKER／WAIT_BANK／WAIT_SRAM` 计数。

**验收：**Softmax→LN→GELU→LN→Softmax 连续切换；随机反压下无上下文串扰，无死锁。

### L4：完整 rsqrt PPA 闭环

**工作：**

- 对真实精确 rsqrt 做完整 DC，不使用综合桩替代验收。
- 提取除法、平方根和控制的关键路径、面积及每组服务周期。
- 对照单 rsqrt、双 rsqrt 和更低延迟算法；任何替代算法先过整数 golden 与全网精度。

**验收：**150 MHz 完整 LN 时序、面积和服务周期均有报告；选择配置时同时列出 Δarea 与完整 Encoder Δcycles。

### L5：真实 Encoder 联调

**工作：**接入 R1／R2、Wc、FFN1／FFN2、GELU、DMA 和下一层 QKV，运行真实单层与多层回归。

**验收：**数值、周期、带宽、Bank、错误和完整精度全部通过，不能只以 LN 单元 PASS 代替系统 PASS。

## 10. 完整 Encoder 集成阶段

| 阶段 | 主要交付 | 进入下一阶段的门槛 |
|---|---|---|
| E0（已完成） | 周期／带宽／Bank 软件调度模型，冻结地址图和数值边界 | 五场景无死锁，Bank 冲突为 0，读写带宽及字节守恒通过；见 `results/encoder_post_e0/E0验收报告.md` |
| E1（已完成） | PV→A→Wc，8 路 bias＋残差，R1 写共享 SRAM | 第 0 层 FP32 残差模式下，Wc／bias／residual／FX16 各 6336 个元素均零位失配，50 Entries、DMA 读回及原 Attention 基线通过；见 `results/encoder_post_e1/E1验收报告.md` |
| E2 | 共享 VXE 的 LN1、FX16 残差副本、MXFP8 Entry 暂存 | L0～L3 全部通过，50 Entries 一致 |
| E3 | FFN1 N=256、8 路 GELU、G 本地量化及 200 Entries | 25344 个 GELU 输出和 G Entries 逐位一致，无明显持续反压 |
| E4 | FFN2 K=256、R2、LN2 和单层 drain | 完整单层 6336 个输出逐位一致，Bank／DMA 无冲突 |
| E5 | LN2 与下一层 QKV 追赶、12 层描述符和权重基址控制 | 多层无测试平台重装载，层间输出逐位一致 |
| E6 | 统一 DC、PPA 对照和 4445 条最终精度 | 完整精度损失≤2 pp，时序无未说明违例，面积来源清晰 |

## 11. 性能估算与验收目标

### 11.1 当前 LN 服务需求

无反压实测中，正常非提前终止组主要出现 157 或 183 cycles；因此每次 25 组 LN 的粗略服务需求为：

```text
25×157＝3925 cycles＝26.17 μs
25×183＝4575 cycles＝30.50 μs
```

这解释了为什么必须采用跨矩阵重叠，而不是只把 LN 接到 Wc 输出端。

### 11.2 E0 逐周期模型对照（非 RTL 实测）

E0 已用逐周期模型替换早期 16734-cycle 手工估算。模型采用 183 cycles／LN 组、四行组追赶、8 路 II=1 GELU、单 MXE、后台 DMA、两个 Activation Bank 和独立 32 B/cycle 读写端口；A_hi 仍使用理论量化尾部：

| 区间 | 周期依据 | E0 模型周期 |
|---|---|---:|
| Q／K／V＋QKᵀ | 当前实测阶段分解 | 5062 |
| PV_lo＋PV_hi | 当前实测阶段分解 | 1696 |
| A_hi 量化尾部 | 70 Blocks×4 cycles，估算 | 280 |
| Wc→LN1→FFN1→FFN2→LN2 drain | 逐周期依赖、DMA、带宽和 Bank 仲裁 | 9827 |
| **单层合计** | 前缀实测／估算加后段模型，非完整 RTL 实测 | **16865 cycles，112.433 μs** |

保守后段的关键事件为：Wc 和 FFN1 在第 800 拍交接，FFN1 最后组在第 4753 拍完成，G_lo 在第 5115 拍就绪并启动 FFN2，FFN2 在第 8315 拍完成，LN2 最后 Entry 在第 9827 拍写回。G_lo 装载尾部造成 362 cycles 的 FFN2 启动等待；G_hi 在第 5492 拍就绪，不阻塞 FFN2_hi。

其他 E0 对照结果：157-cycle LN 为 15591 cycles；四路 GELU 为 19222 cycles；第 0 层 FP32 残差为 17633 cycles。跨层简化模型的下一层 QKV 在第 8315 拍启动，对应 15353-cycle 层间发射间隔，`nextq_wait_hi=0`；该值不是 12 层实测。完整数据见 `vxe_design/results/encoder_post_e0/E0验收报告.md`。

### 11.3 建议门槛

1. **第一版完整单层功能目标：**不超过 20000 cycles，即 133.33 μs@150 MHz，包含最后一次 LN2 drain，不包含测试平台预装和最终验证读回。
2. **优化目标：**在数值不变且不新增大 SRAM 宏的前提下，以 E0 的 16865-cycle 单层模型和 15353-cycle 简化跨层发射间隔为对照，后续用 RTL 实测替换。
3. **多层目标：**单独报告 LN2 被下一层 QKV 隐藏后的稳态周期，禁止用多层平均值掩盖单层尾延迟。
4. **带宽目标：**无持续 starvation；所有 DMA 等待都有原因计数，共享 SRAM 读写均不超过各自 32 B/cycle。
5. **精度目标：**相对当前冻结父版本不引入未审查预测变化；最终相对 E0 的 Top-1 损失不超过赛题 2 pp。

如果第一版超过 20000 cycles，必须先根据 `WAIT_*` 和阶段周期定位，不允许直接以增加 MXE 或复制整套 VXE 作为默认修复。

## 12. 性能与面积配置对照

| 配置项 | 面积优先基线 | 性能增强备选 | 决策方式 |
|---|---|---|---|
| LN rsqrt | 保留一套精确串行单元 | 双单元、多上下文或更低延迟算法 | 必须给出完整 rsqrt 面积和全 Encoder 周期差，不凭 LN 单元周期决定 |
| GELU | 8 路 II=1 是隐藏矩阵输出的性能基线 | 4 路 II=1 作为减面积对照 | 4 路理论上最多使 FFN1 增加约 3200 cycles；以真实 stall 和 DC 面积决定 |
| bias／残差 | 8 路 FP32 II=1，复用已验证合同 | 4 路或 ACC65 直接定点融合 | 4 路可能损失 Wc／FFN2 吞吐；ACC65 路线需重新冻结数值和精度 |
| LN／GELU 量化 | 共享 8 路 E4M3／Entry 执行器＋独立 GELU 双 Block Buffer | 为 GELU 增加独立编码器 | 先验证 160／183 服务模型和真实 stall，持续不足才复制 |
| Activation Buffer | 现有 2 Bank＋共享 SRAM Entry 解耦 | 第三 Bank 或额外 G_hi Buffer | 第三 128-Entry Bank 数据容量为 16896 B；只有实测收益覆盖宏面积和控制才采用 |
| LN 行工作区 | 复用 512 B，原位 Y 覆盖 | 增加第二组 512 B 上下文 | 先判断瓶颈是否真是 rsqrt／输入空闲，不为低收益复制寄存器 |
| PV 输出 | 保留 FP32＋通用量化器 | ACC65 直接量化并直写 | 只有数值、精度、带宽和时序全部通过才替换基线 |

### 推荐默认选择

第一版采用：**单精确 rsqrt＋8 路 GELU／后处理＋共享 8 路编码执行器＋现有双 Activation Bank＋共享 SRAM 解耦**。这是在“尽可能隐藏向量延迟”和“不过早复制大存储及除法器”之间的平衡方案。

考虑到 12 层即使达到 20000 cycles／层也仍远低于 1 秒音频预算，若 4 路 GELU 的 DC 面积明显更低且完整精度、时序均通过，可以把 4 路版本作为最终面积优化候选；但必须明确记录其增加的完整 Encoder 周期，而不是只报告 GELU 单元面积。

## 13. 验证计划

### 13.1 数值验证

1. 保持现有 Softmax、LayerNorm、MXFP8 GEMM 的冻结回归全部通过。
2. Wc／FFN2 验证两次 FP32 加法的中间结果和最终 R1／R2。
3. FFN1 验证 256 个 bias、全部 GELU LUT 边界、末行和无效 lane。
4. 每个四行组检查 X1／X′ 的 FX16 残差副本与 MXFP8 解码来源一致。
5. 完整单层逐元素通过后，再跑 12 层和 4445 条 validation。

### 13.2 协议与存储验证

1. 断言同一 Activation／Weight Bank 不会同拍读写。
2. 断言 S FIFO credit 不超 128，LN 每组严格消费 32 Entries。
3. 断言 `vector_ready` 之前 Entry 未完整写入共享 SRAM。
4. 断言 `bank_ready` 之前 DMA 未完成目标 Entry 和 scale 写回。
5. 随机插入 SRAM 仲裁、Packer、DMA 和输出反压，检查数据及 metadata 稳定。
6. 对共享 SRAM 地址做生命周期看门狗，禁止已释放区域仍被描述符访问。

### 13.3 性能验证

每个阶段至少记录：

```text
stage_start／stage_end
mxe_issue_cycles
vector_input／output_cycles
rsqrt_busy／wait_cycles
gelu_stall_cycles
packer_arbitration_wait
sram_read／write_grant_and_bytes
bank_wait／dma_wait／quant_wait
ln_tail_exposed_cycles
```

性能优化只允许改变调度和非数值流水，不允许无声改变 E4M3 code、scale、Y、Entry 地址或输出顺序。

## 14. 主要风险与回退策略

| 风险 | 表现 | 回退策略 |
|---|---|---|
| 完整 rsqrt 面积或时序过大 | 完整 LN DC 不收敛 | 先做多周期和资源复用；再比较替代算法，不用 rsqrt 桩面积签核 |
| 8 路 GELU 面积过大 | DC 增量明显，布线压力大 | 评估 4 路 II=1，接受有证据的周期增加 |
| 共享编码执行器持续不足 | GELU 或 LN 长期反压 | 优化仲裁和空闲拍利用；仍不足再增加独立编码器 |
| SRAM 关键拍冲突 | 总量足够但 MXE／LN 仍 stall | 调整地址 Bank、优先级的类矩阵窗口；最后才增加专用 Buffer |
| Bank 所有权错误 | 数据覆盖、重复或下一层读到旧 Entry | 回退到整组屏障，确认正确后逐步恢复四行组追赶 |
| 第 0 层残差格式引入额外量化 | 首层误差或预测翻转 | 保留 FP32 残差和独立带宽调度，不强行统一为 FX16 |
| 精度被系统集成改变 | 单元 PASS 但全网下降 | 逐阶段比较 R1／X1／G／R2／X′，回退到最后一个逐位一致边界 |

## 15. 追溯文件

- `KWT-1计算流程与规模.md`
- `attention_top/KWT-1当前实现与待实现流程.md`
- `attention_top/单层Attention参数与优化方向.md`
- `Softmax算子设计计划书.md`
- `vxe_design/VXE双模式复用清单.md`
- `vxe_design/LayerNorm_FX16定点与三遍流水接口冻结规格.md`
- `vxe_design/results/LayerNorm_FX16三遍流水RTL逐位对拍验收报告.md`
- `vxe_design/results/LayerNorm流水化局部DC报告.md`
- `_github_upload/kwt-1_accelerator/encoder_hw/FP32_ADD_SPEC.md`
- `_github_upload/kwt-1_accelerator/encoder_hw/GELU_SPEC.md`
- `_github_upload/kwt-1_accelerator/encoder_hw/POST_SPEC.md`
