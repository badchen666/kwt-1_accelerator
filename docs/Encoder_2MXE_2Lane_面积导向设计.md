# KWT-1 Encoder 2 MXE × 2 lane 面积导向设计

## 1. 目标与边界

本工程是 `encoder_top` 的独立缩算力版本，原 4 MXE × 4 lane 工程保持不变。目标不是只删除算术单元，而是在保持 KWT-1 数值结果和完整 Encoder 功能的前提下，同步缩减可以随 tile 吞吐量下降的 Buffer、寄存器和 SRAM 位宽。

目标配置：

- MXE：2 个独立阵列，每阵列 2 lane；每个输出 tile 为 2×2。
- VXE／Softmax 向量数据通路：4 lane，即每拍处理 2 行×2 列的 16 bit 数据。
- Activation／Weight 复用 Buffer：每 Entry 保存 2 个 MXFP8 block，不再保存 4 个。
- 共享 SRAM：仍为 512 KiB，32 B 读写接口和 MXFP8 每 32 元素一个 block 的离线布局不变。
- LayerNorm 的 64 维归一化、Softmax 的 99 维行、FFN 的 256 维中间层均不变；缩算力不能改变模型维度。

当前文档是新版的实现基线。完整端到端周期和 DC 面积必须在 RTL 改造及回归后实测，不能用算术单元比例直接冒充实测结果。

## 2. 为什么不能把所有 Buffer 直接减半

2×2 tile 只改变每拍产出，不改变矩阵总元素数。若 Entry 位宽减半而 Entry 数不变，单个 AB／WB Bank 的逻辑容量降为原来的一半。以下任务在原连续调度下会超出半容量：

- Softmax P：99×99，按 2 行组织并补齐 K=128 时需要 200 个半宽 Entry。
- PV_lo：64×64、K=99，Activation 侧需要 128 个半宽 Entry，恰好达到单 Bank 上限。
- FFN1／FFN2 的 W1／W2：512 个 MXFP8 block，需要 256 个半宽 Entry。
- FFN 高半 G：288 个 block，需要 144 个半宽 Entry。

因此必须采用分块装载和分块计算，不能仅修改 `LANES` 或 `DEPTH`。

S Vector 和 EXP FIFO 当前各由 8 个 `RAMTP128X16` 构成。只把逻辑深度从 128 改为 64 仍然例化同样的 128 深宏，不会降低宏面积；必须将每拍向量从 4 行×2 列降为 2 行×2 列，使物理位宽减半。

通用 FP32→MXFP8 量化器以 32 个 FP32 为一个独立 block，两个 1024 bit Buffer 用于双 outstanding 和 DMA 32 B 回拍，不随 MXE tile 缩小。可缩减的是后端 Entry Packer，而不是量化数学位宽或共享 SRAM 块大小。

## 3. 冻结的数据格式

| 项目 | 4×4 基线 | 2×2 新版 |
| --- | ---: | ---: |
| MXE 阵列 | 4×4 lane | 2×2 lane |
| FP32 输出 tile | 16×32＝512 bit | 4×32＝128 bit |
| ACC65 输出 tile | 16×65＝1040 bit | 4×65＝260 bit |
| Q8.8／FX16 输出 tile | 16×16＝256 bit | 4×16＝64 bit |
| 行／列有效掩码 | 4 bit＋4 bit | 2 bit＋2 bit |
| AB／WB Entry | 4×(256 bit code＋8 bit scale)＝1056 bit | 2×(256 bit code＋8 bit scale)＝528 bit |
| AB／WB 每 Bank 深度 | 128 Entries | 128 Entries |
| S Vector 每拍数据 | 4 行×2 列×16＝128 bit | 2 行×2 列×16＝64 bit |
| EXP FIFO 每拍数据 | 128 bit | 64 bit |
| Softmax 概率 Block | 4 行×32 列×16＝2048 bit | 2 行×32 列×16＝1024 bit |
| 通用量化器输入 | 2×32 FP32 双 Buffer | 保持不变 |
| 量化后端 Entry Packer | 4 block 拼装 | 2 block 拼装 |

行组号和列 tile 号的解释改为：

```text
row = row_group × 2 + local_row
col = col_tile  × 2 + local_col
```

KWT-1 的 99 行／99 列任务因此使用 50 个行组／50 个列 tile，最后一组有效掩码为 `2'b01`。

## 4. 存储缩减清单

### 4.1 AB／WB 乒乓复用 Buffer

每类 Buffer 从 2 Bank×1056 bit×128 改为 2 Bank×528 bit×128，逻辑位数减半。

在 `RAMSP128X16` 上：

- 原每 Bank：`ceil(1056/16)=66` 个宏；每类双 Bank 共 132 个。
- 新每 Bank：`ceil(528/16)=33` 个宏；每类双 Bank 共 66 个。
- AB＋WB 合计由 264 个降为 132 个，预计减少 132 个 `RAMSP128X16`。

深度保持 128，避免引入第二级深度宏；通过调度分块解决容量减半后的驻留问题。

### 4.2 S Vector 与 EXP FIFO

每拍向量位宽减半后，两类 FIFO 均由 8 个 `RAMTP128X16` 降为 4 个，合计由 16 个降为 8 个。

首版保持 128 项深度：

- Softmax 每个 2 行组需要 50 个列对，容量足够。
- FFN 每个 2 行组仍有 64 个列 tile、128 个列对，需要完整 128 项。
- 128 项以下不会继续减少现有宏数量，不为无收益的缩深度引入调度风险。

### 4.3 量化与 Entry 相关寄存器

- `dma_weight_adapter`／`dma_activation_adapter`：4×256 bit code＋4×8 bit scale 降为 2×256＋2×8。
- `dma_quant_buffer_packer`：同样改为双 block 拼 Entry。
- Softmax／LN／GELU 的 signed Entry：1024 bit code＋32 bit scale 降为 512 bit＋16 bit。
- G_hi 串行 Entry Buffer：同步减半；共享 SRAM 中每个源 block 的 128 B 步长不变。

通用量化器的两个 1024 bit 输入 Buffer 保留，避免破坏 32 元素 block 和双 outstanding 协议。

### 4.4 tile 与流水中转寄存器

- E203 writer FIFO：8×512 bit 降为 8×128 bit，节省 3072 bit，深度不变。
- N6 ACC FIFO：16×256 bit Q8.8 降为 16×64 bit，节省 3072 bit。
- FFN response FIFO：8×256 bit 降为 8×64 bit，节省 1536 bit。
- MXE 输出、ACC→Q8.8／FX16 转换、残差和 GELU 输入寄存器随 lane 数缩减。
- LayerNorm 的 gamma／beta、bias 的 64 维参数和 FFN b1 的 256 维参数不因阵列缩减而减少。

## 5. VXE 改造

### 5.1 Softmax

数据通路改为 2 行：

- 行最大值：4 路降为 2 路；行组有效位图由 25 组扩为 50 组。
- 分母累加：4×22 bit 降为 2×22 bit。
- reciprocal：4 路降为 2 路，或复用现有 4 路模块但只保留两路有效；最终面积以 DC 优化结果为准，优先实现真实双路。
- EXP、normalize：8 lane 降为 4 lane。
- 概率双 Block Buffer：2048 bit 降为 1024 bit。
- P Entry Packer：每拍编码 4 个 E4M3，每 Entry 仅含 2 行。

Softmax 的数学公式、LUT、舍入和 block 边界保持不变。

### 5.2 LayerNorm 与 GELU

- 复用现有 `ln_q88_online_stats4` 和 `ln_q88_normalize4` 的 4-lane 数据路径。
- 每个 LN 调度组由 4 行改为 2 行；32 个列对保持不变。
- S Buffer 的 slot 地址映射随 64 bit 数据宽度调整，必要时增加 slot 数，不能将两个 2 行组强行拼回 128 bit。
- GELU 使用 4 个相同 LUT/Q20 lane，输入／输出均为 64 bit。
- LN／GELU 继续共享唯一 S Vector、signed Block Buffer 和 Entry Packer，不恢复私有副本。

## 6. 分块调度原则

新版调度器以 2 行×2 列为最小 GEMM tile，并按半宽 Entry 地址递增。

必须满足：

1. 单次 Activation／Weight Fill 的目标 Entry 不超过 128。
2. Softmax P 不再等待完整 99 行全部驻留后才启动 PV；按 PV 行块生成并消费 P，或采用不越界的乒乓分块。
3. PV_lo 的 128 Entry 上限包含全部 K-block，不能在基址非零时越界。
4. W1／W2 按输出列块拆分，每次最多 256 个 block；权重列块与对应 GEMM 列 tile 一致。
5. G_hi 按不超过 256 block 的块回载 AB，再执行对应 FFN2 分块。
6. 保留 ping-pong Bank 所有权检查，不允许通过关闭检查掩盖同 Bank 冲突。
7. 描述符数量和阶段号位宽按拆分后的实际任务数扩展，不再硬限制为 16 阶段。

先完成直接调度端到端，再把相同任务序列映射到共享 SRAM 描述符和真实 E203 序列器，避免同时调试两套控制链路。

## 7. 实施顺序与门禁

### P0：阵列和 Entry 原语

- 参数化 2×2 MXE、半宽 AB／WB、双 block DMA adapter 和量化 Packer。
- 单元测试：相同输入下，2×2 输出必须与 4×4 参考中对应 2×2 子 tile 逐位一致。
- 检查 SMIC40 映射为每 Bank 33 个 `RAMSP128X16`。

### P1：4-lane VXE

- 完成 Softmax、S Vector、EXP、概率 Buffer、LN／GELU 和 Entry Packer 的半宽改造。
- 单元测试：Softmax、LN、GELU 数值与已验收 Golden 逐位一致，反压和 last 协议无错误。

### P2：完整直接调度 Encoder

- 改造 N6、FFN spill／response、writer 和直接调度任务拆分。
- 真实 `sample00_down` 全层独立整数 Golden 全项 0 失配。
- 检查 AB／WB 越界、同 Bank 冲突、共享 SRAM 峰值和任务覆盖。

### P3：E203 与 12 层

- 扩展描述符阶段序列并接入真实 E203。
- 完成单层 E203 验收后，再运行 12 层逐层链接回归。

### P4：PPA

- 对不包含 E203 的 `dma_parallel_top` 先跑同口径 DC，隔离 2×2 数据通路的面积收益。
- 再对包含 E203／序列器的顶层评估控制开销。
- 报告 Total cell area、标准单元、各类 SRAM 宏数量及实测周期，不把预估当实测。

## 8. 验收底线

- 最终 LN1／LN2 Y、Entry codes／scales 与整数 Golden 全项 0 失配。
- Q／K／V、Softmax P、PV、AWc、FFN1 ACC65、GELU、G、FFN2 等已比较项目保持逐位一致。
- 任何 FIFO overflow／underflow、tile drop、描述符越界和 AB／WB Bank 冲突均为 0。
- 若某项存储保留原尺寸，必须说明模型维度、宏几何或协议原因，不以“后续再优化”代替审计。

## 9. 实测验收结果（2026-11-09）

### 9.1 单层与真实 12 层 RTL

直接调度单层核心为 **56,138 cycles／374.253333 µs@150 MHz**；含初始 X／Wq 装载为 **56,797 cycles／378.646667 µs**。其中 Attention＋LN1 为 25,198 cycles，FFN1＋GELU＋量化为 14,407 cycles，FFN2＋LN2 为 16,533 cycles。

真实 E203＋共享 SRAM 任务序列器版本使用 **133 个描述符**，单层结果如下：

| 计时口径 | 单层 cycles | 单层时间@150 MHz | 真实 12 层累计 cycles | 真实 12 层时间@150 MHz |
| --- | ---: | ---: | ---: | ---: |
| doorbell→done | 58,005 | 386.700000 µs | 696,060 | 4.640400 ms |
| 引擎 core | 57,335 | 382.233333 µs | 688,020 | 4.586800 ms |
| boot→complete | 58,028 | 386.853333 µs | 696,336 | 4.642240 ms |

12 层使用每层真实权重，下一层 X 来自上一层实际 RTL LN2 Q8.8 输出。每层均通过 `FULL_ENCODER_INDEPENDENT_GOLDEN_PASS` 和 `E203_RTL_ENCODER_2X2_PASS`，汇总状态为 `KWT1_12LAYER_RTL_PASS`。Q／K／V／P／A／G 有效数据均逐位一致；99 行任务末块的无效 lane 允许 `0x00/scale=0` 或 `0x80/scale=127` 两种零编码，比较器单独检查，不放宽有效数据。

12 层结果是 **12 次独立完整层 RTL 运行的实测求和**，不是一次 doorbell 连续执行 12 层；不包含逐层 host 权重预载、patch projection、位置／class-token 设置及分类头。

结果文件：`sim/results/kwt1_12layer/summary.json`。单层日志：`sim/build/e203_run_2x2.log`。

### 9.2 DC 实测面积

DC 批次 `run_20261109_212431` 已通过，顶层为 `dma_parallel_top`，条件为 SMIC40 HVT、TT／1.10 V／25 ℃、6.667 ns、`compile_ultra -no_autoungroup`、pre-layout。E203／任务序列器未例化，512 KiB 共享 SRAM 保持零面积黑盒；因此下表是 **AI Engine 数据通路及已计价私有宏的面积，不是完整 SoC 或最终 die 面积**。

| 组成 | 4×4 基线（mm²） | 2×2 实测（mm²） | 变化 |
| --- | ---: | ---: | ---: |
| 组合逻辑 | 0.781502472600 | 0.365599871723 | −0.415902600877 |
| 非组合逻辑 | 0.545875086696 | 0.281363945204 | −0.264511141492 |
| **标准单元合计** | **1.327377559296** | **0.646963816927** | **−51.260000%** |
| 已计价 SRAM 宏 | 0.784385736328 | 0.392192868164 | **−50.000000%** |
| **Total cell area** | **2.111763295624** | **1.039156685091** | **−1.072606610533，−50.791990%** |

宏数量与预期完全一致：

- `RAMSP128X16`：264→**132**；AB／WB 各为双 Bank×33 宏。
- `RAMTP128X16`：16→**8**；共享 S Vector Buffer 4 个＋Exp FIFO 4 个。
- FFN1 spill 私有宏仍为 0；E203 和 512 KiB 共享 SRAM 不计入上述面积。

主要层次面积：`u_mxe` 0.4819071489 mm²、`u_softmax` 0.1831018105 mm²、`u_n6_ln` 0.0944468110 mm²、`u_ffn1_gelu` 0.0906266257 mm²、`u_n6_stream` 0.0574847287 mm²。各层次包含其子层次，不可重复相加。

### 9.3 面积／延迟权衡与时序边界

4×4 基线的 E203 单层 doorbell→done 为 18,148 cycles，真实 12 层累计 217,776 cycles／1.451840 ms。2×2 的面积约为基线的 **49.208010%**，但 12 层时间为其 **3.196220 倍**，即增加 **219.621997%**。因此本版本适合面积优先目标，不是吞吐率优先目标。

主时钟 setup：WNS＝0.00 ns、TNS＝0.00 ns、0 条违例，150 MHz pre-layout setup 收敛；`softmax_sram_write` slack＝+2.82 ns。仍有 8 条报告显示精度级 hold 余项（总 −0.01 ns）、2 条 max-transition（总 −0.01）及 29 条 min-capacitance 显示精度余项（总 −0.01），不能据此宣称完整时序／DRC signoff。

完整 DC 报告：`results/dc_full_encoder_smic40_150MHz/run_20261109_212431/`。本轮还修正了 DC 2018 的声明兼容性和两处 FFN 端口显式位宽匹配；修正后的单层 E203 回归已重新通过，数值行为不变。

### 9.4 2×2 完整单层数据流泳道图

![2×2 完整单层 Encoder 实测数据流泳道图](images/encoder_full_swimlane_2x2.png)

本图直接读取最终 RTL 的 `timeline.json` 和逐拍 `traffic.csv`，不是将 4×4 时间轴等比例拉伸。计时从初始 X／Wq 装载开始，全程 **56,797 cycles／378.646667 µs@150 MHz**，其中核心计算 **56,138 cycles**；AB／WB 每次读写为 **66 B／Entry**。

- Softmax 按 **50 个两行组**交叠执行，QK_lo／QK_hi 分别为 32／18 组。
- FFN1 按 **2 个列半区×7 个行块**调度；每个微块的 MXE 与 bias＋GELU＋量化边界均保留。
- FFN2 按 **7 个行块×2 个列半区**调度，G 按 r0／r16／…／r96 回载。
- 绿色表示共享 SRAM 数据读取，蓝色／橙色表示 AB／WB 读写，白色竖条纹表示非连续或分组访问。
- 四个 AB／WB Bank 的同 Bank 读写冲突均为 **0**；共享 SRAM 读、写峰值均为 **32 B／cycle**。

绘图脚本：`tools/plot_full_encoder_swimlane.py`。高清 PNG 与 SVG 位于 `docs/images/encoder_full_swimlane_2x2.*`，流量核查汇总位于 `sim/results/encoder_full/traffic_summary_with_init.json`。

### 9.5 十二层真实 SAIF 功耗

在 `run_20261109_212431` 的同一 mapped DDC 上，读入十二层真实 KWT-1 RTL 仿真累计 SAIF 后，`dma_parallel_top` 的活动率功耗主结果更新为 **171.730 mW@150 MHz**。原 **155.564 mW** 无向量结果继续保留为历史基线；新结果增加 **16.166 mW／10.39%**。

| 功耗分项 | 无向量基线 | 十二层 SAIF＋DC 传播 |
| --- | ---: | ---: |
| Switching | 92.102 mW | 94.894 mW |
| Internal | 63.367 mW | 76.741 mW |
| Leakage | 94.807 µW | 94.741 µW |
| **Total** | **155.564 mW** | **171.730 mW** |

高精度分项为动态功耗 **171.6353 mW**、泄漏功耗 **94.7405 µW**。SAIF 直接用户注解覆盖率为 **Nets 22.79%（67,438／295,952）**、**Ports 100%（5,869／5,869）**、**Pins 28.32%（301,699／1,065,269）**；其余节点主要由 DC 传播活动率处理，且报告仍有未注解时序单元输出警告。因此该结果是“真实十二层 SAIF 注解＋DC 传播”的功耗分析，不是全节点直接实测或 signoff 功耗。

功耗条件保持 SMIC40 HVT、TT／1.10 V／25 ℃、6.667 ns、150 MHz、pre-layout。结果不包含 E203／任务序列器和零功耗黑盒的 512 KiB 共享 SRAM；132 个 `RAMSP128X16` 与 8 个 `RAMTP128X16` 继续计入，与面积章节边界一致。

十二层活动率合并窗口为 728,616 个时钟 tick，十二层 `full_done_cycle` 求和为 728,532，84 tick 差额来自复位；该窗口用于功耗活动率，不替代第 9.1 节的 E203 性能计时。十二层输入哈希、逐层摘要、SAIF 哈希及每层三项 LN2 输出逐位一致性均已独立复核，审计状态为 `KWT1_12LAYER_SAIF_POWER_AUDIT_PASS`。

完整报告：`results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer/KWT1十二层SAIF功耗报告.md`；机器可读审计：`results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer/verification_summary.json`。原无向量报告 `results/dc_full_encoder_smic40_150MHz/run_20261109_212431/reports/power_hier.rpt` 未覆盖或删除。

### 9.6 五域模块级时钟门控（2026-11-10）

对 MXE、Softmax、LN 算术核心、LN／GELU 共享量化域和 FFN1＋GELU 实施五组低电平透明锁存式无毛刺门控，并保留 16 拍流水线排空窗口。十二层 direct＋E203 回归、逐层摘要和三项 LN2 输出逐位比较全部通过，所有功能周期不变。

| 项目 | 未门控 | 五域门控 | 变化 |
| --- | ---: | ---: | ---: |
| **非时钟分布功耗** | **80.8167 mW** | **59.6810 mW** | **−21.1357 mW／−26.152639%** |
| Internal | 76.7139 mW | 55.5731 mW | −21.1408 mW |
| Switching | 4.0091 mW | 4.0146 mW | +0.0055 mW |
| Leakage | 94.4097 µW | 94.3936 µW | −0.0161 µW |
| Total cell area | 1.039156685091 mm² | 1.038089280126 mm² | −0.102718% |
| 单层核心能耗（非时钟分布） | 30.245919 µJ | 22.335813 µJ | −7.910106 µJ |
| 单层核心周期 | 56,138 cycles | 56,138 cycles | 0 |

非时钟分布功耗统一采用 DC `memory＋register＋combinational＋sequential＋io_pad＋black_box` 组 Total。门控版直接读取层次顶层会得到 487.136 mW，但其时钟网络组为 427.4492 mW 且含负内部功耗项；这是 pre-CTS 多个高扇出生成时钟网分别计价造成的失真，故原始异常值仅保留作证据，不用于收益结论。第 9.5 节 171.730 mW 包含原口径时钟网络，不能与本节 59.6810 mW 直接相减。完整时钟树收益需 CTS 后评估。

真实 SAIF 中 MXE、Softmax、LN、共享量化、FFN1＋GELU 域分别关断 8.145098%、91.098118%、69.582081%、67.776177%、77.742825% 的时间。门控版 SAIF 直接注解率为 Nets 22.75%、Ports 100%、Pins 28.29%，其余由 DC 传播／默认活动率处理，仍有 `PWR-415`，不是全节点实测。

门控后五个生成时钟均受 6.667 ns 约束，QoR setup／hold 违例路径均为 0；132 个 `RAMSP128X16` 与 8 个 `RAMTP128X16` 数量不变。工艺、黑盒和 E203 边界与第 9.5 节一致，仍有 6 条 max-transition 报告项，不视为 signoff。

完整报告：`results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate/KWT1十二层模块级门控功耗报告.md`；审计状态为 `KWT1_12LAYER_CLKGATE_POWER_AUDIT_PASS`，机器可读结果位于同目录 `verification_summary.json`。

### 9.7 完整时钟网络功耗修正（2026-11-10）

第 9.5 节 171.730 mW 与第 9.6 节原始 487.136 mW 都受 DC 高扇出简化负载影响，不再作为总功耗结果。诊断发现门控版根时钟和五个门控时钟均被赋予 1000 pF 合成负载。现已在两版 DDC 读取前统一设置 `high_fanout_net_threshold=0`，保留全部 `clock_network`，按完整引脚电容和 wire-load 重新计算。该结果仍是 pre-CTS 估算，不是布局后时钟树 signoff。

| 完整 AI Engine 指标 | 未门控 | 五域门控 | 变化 |
| --- | ---: | ---: | ---: |
| **总功耗（含时钟网络）** | **84.0208 mW** | **62.4336 mW** | **−21.5872 mW／−25.692686%** |
| 其中 clock_network | 3.2041 mW | 2.7526 mW | −0.4515 mW／−14.091320% |
| 非时钟分布部分 | 80.8167 mW | 59.6810 mW | −21.1357 mW／−26.152639% |
| 单层 E203 窗口完整能耗 | 32.490843 µJ | 24.143073 µJ | −8.347770 µJ |
| **十二层完整能耗** | **389.890120 µJ** | **289.716877 µJ** | **−100.173243 µJ** |

修正后未门控根时钟负载为 33.654 pF；门控后根时钟与五个门控时钟合计 33.675 pF，两者基本一致，验证负载仅被拆分而没有重复复制。两版最终日志均无 Error。功能周期、面积、SRAM 数量和 SAIF 覆盖率与第 9.6 节一致，十二层完整推理吞吐率保持 215.498664 task/s。

功耗边界按确定要求仅包含 AI Engine 及其 132 个 RAMSP128X16、8 个 RAMTP128X16，不包含 E203、任务序列器和 512 KiB 共享 SRAM。正式结果以 `results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_complete_clock/verification_summary.json` 为准，独立审计状态为 `KWT1_12LAYER_COMPLETE_CLOCK_POWER_AUDIT_PASS`。

### 9.8 增量 DRC 修复与功耗复核（2026-11-11）

在不修改算子 RTL 数据通路、不放宽设计规则或时钟约束的前提下，对门控版映射网表执行两轮增量 DRC 修复。共享 SRAM 黑盒改用接口 Liberty 模型，以 RAMSP4096X16 的真实输入引脚电容描述 30 条地址网络和 1 条写使能网络，替代不能计入 `min_capacitance` 检查的普通网络 `set_load`。

最终 `max_transition`、`max_capacitance`、`min_capacitance` 均为 0 条；setup／hold 违例路径和 TNS 均为 0，最差 setup WNS 为 +0.000016 ns，最差 hold WNS 为 +0.049184 ns。总面积由 1.038089280126 mm² 变为 **1.038408799330 mm²**，增加 0.030780%。

使用十二层真实 SAIF 和同一边界模型复算完整时钟网络功耗，结果为 **61.3499 mW**，十二层 696060 cycles／4.6404 ms 对应 **284.688076 µJ**。功能 RTL 未变，但新映射网表尚未重新执行门级功能仿真；结果仍属于 pre-layout 估算。完整证据见 `results/dc_full_encoder_smic40_150MHz/DRC修复与十二层SAIF功耗复核报告.md`。

### 9.9 E203 DTCM→共享 SRAM 真实固件搬运（2026-11-12）

在 `encoder_e203_top` 中新增 32-bit `mem_icb` 到共享 SRAM 的写通路：`0xA0000000--0xA007FFFF` 映射到 512 KiB 共享 SRAM，四个 CPU 字节写使能扩展为原生 32 B 写掩码；序列器 CSR 与完成标志从该地址页中排除。AI Engine 算子、共享 SRAM 和 133 项描述符调度未修改。

每层 DTCM 流由 4,446 个“记录头＋有效载荷”组成，共 27,855 words／111,420 B。34 条 RV32 固件指令对完整记录执行 `LW/SW`，对稀疏 1 B scale 执行 `LBU/SB`。原 64 KiB DTCM 无法容纳该流，因此本实测配置将 DTCM 扩为 **128 KiB**。测试平台仅在 CPU 复位释放前初始化 ITCM／DTCM，不再直接写共享 SRAM；每层实际完成 **23,409 次** CPU→共享 SRAM 写事务。

| 计时口径 | 单层 cycles | 单层时间@150 MHz | 十二层累计 cycles | 十二层时间@150 MHz |
| --- | ---: | ---: | ---: | ---: |
| boot→doorbell，包含完整固件搬运 | 208,545 | 1,390.300 µs | 2,502,540 | 16.683600 ms |
| 首笔→末笔共享 SRAM 写跨度 | 208,512 | 1,390.080 µs | 2,502,144 | 16.680960 ms |
| doorbell→done | 58,005 | 386.700 µs | 696,060 | 4.640400 ms |
| **boot→complete，搬运＋计算总耗时** | **266,563** | **1,777.086667 µs** | **3,198,756** | **21.325040 ms** |

十二层状态为 `KWT1_12LAYER_RTL_PASS`，每层均为 `FULL_ENCODER_INDEPENDENT_GOLDEN_PASS` 与 `E203_RTL_ENCODER_2X2_PASS`；LN1／LN2 Y、Entry data、Entry scale 均为 0 失配，doorbell→done 和 core 周期与原结果完全一致。累计写事务为 280,908 次，DTCM 流总量为 1,337,040 B。结果位于 `sim/results/kwt1_12layer_dtcm/summary.json`；该计时仍不包含测试平台初始化 ITCM／DTCM、patch projection 和分类头，也不是一次 doorbell 连续执行十二层。

### 9.10 32 B 记录固件展开与绝对地址记录头（2026-11-12）

在保持 DTCM 流为 111,420 B、每层 23,409 次共享 SRAM 写事务不变的前提下，将 32 B 记录展开为 8 组固定偏移 `LW/SW`，删除逐字循环中的源／目的地址递增、剩余字节计数和回跳分支。记录头改为直接携带 32 B 对齐的绝对目标地址，bit0 标记 1 B scale，删除每条记录的移位与基址加法。固件静态规模为 41 条指令，但完整记录的动态指令数显著下降。

| 计时口径 | 展开前单层 | 展开后单层 | 展开后十二层 | 收益 |
| --- | ---: | ---: | ---: | ---: |
| boot→doorbell | 208,545 | **167,143** | **2,005,716** | 单层减少 41,402 cycles／19.852790% |
| 首笔→末笔共享 SRAM 写跨度 | 208,512 | **167,119** | **2,005,428** | 写跨度同步缩短 |
| doorbell→done | 58,005 | **58,005** | **696,060** | 不变 |
| **boot→complete** | **266,563** | **225,161** | **2,701,932** | 单层／十二层均减少 15.531788% |

展开后单层总耗时为 **1,501.073333 µs@150 MHz**，十二层总耗时为 **18.012880 ms**，相比展开前的 21.325040 ms 节省 **496,824 cycles／3.312160 ms**。十二层输入哈希与原始 RTL 链接结果一致，每层写次数、独立 Golden、E203 数值比较均通过，LN1／LN2 六项失配计数全部为 0。结果位于 `sim/results/kwt1_12layer_dtcm_unrolled/summary.json`，独立审计位于同目录 `sysbus_preload_analysis.json`。

### 9.11 相邻 32 B 记录的 16 项 burst 合并（2026-11-12）

将目标地址连续的 16 个完整 32 B 记录合并为一个 type 2 burst，固件用 128 组固定偏移 `LW/SW` 一次拷贝 512 B；不足 16 项的连续余量保留单记录路径，1 B scale 也保持原路径，避免为零散记录增加 burst 计数与循环开销。每层形成 **59 个 burst16**，覆盖 944 条完整记录，另有 1,765 条单完整记录和 1,737 条 scale 记录。流记录头由 4,446 降为 **3,561**，DTCM 流由 111,420 B 降为 **107,880 B**，但共享 SRAM 写入仍严格保持每层 **23,409 次**。

burst 路径的固件静态规模由 41 增至 **301 条指令**，以减少动态记录头解析和循环收尾。下表以第 9.10 节的单记录展开版为直接基线：

| 计时口径 | 展开版单层 | burst16 单层 | burst16 十二层 | 相对展开版收益 |
| --- | ---: | ---: | ---: | ---: |
| boot→doorbell | 167,143 | **165,395** | **1,984,740** | 单层减少 1,748 cycles／1.045811% |
| 首笔→末笔共享 SRAM 写跨度 | 167,119 | **165,369** | **1,984,428** | 单层减少 1,750 cycles |
| doorbell→done | 58,005 | **58,005** | **696,060** | 不变 |
| **boot→complete** | **225,161** | **223,413** | **2,680,956** | 单层／十二层均减少 0.776333% |

burst16 单层总耗时为 **1,489.420000 µs@150 MHz**，十二层总耗时为 **17.873040 ms**，相比展开版再节省 **20,976 cycles／139.840 µs**。十二层状态为 `KWT1_12LAYER_RTL_PASS`，每层独立 Golden、E203 数值比较及 LN1／LN2 六项失配检查全部通过；输入哈希与原始 RTL 链接结果一致。审计还将十二层实际 DTCM 流逐层展开，与原始预载记录的地址、写掩码和全部 payload 逐项对拍，结果为 `PASS`。

结果位于 `sim/results/kwt1_12layer_dtcm_burst16/summary.json`，独立审计位于同目录 `sysbus_preload_analysis.json`。本轮仅修改 DTCM 流生成和 RV32 固件，未修改 AI Engine RTL，也未重新运行 DC，因此不宣称新的面积或功耗实测结果。

### 9.12 16 项 packed scale blob（2026-11-12）

将 Entry scale 的独立记录按 **128 B 固定目的步长**划分为 type 3 burst：16 个 scale 在 DTCM 中紧凑占 16 B，固件用 16 组固定偏移 `LBU/SB` 写入 `0 … 15×128` 的 scale slot，不需要移位、动态地址计算或组内循环。16 项是目的偏移不超过 `SB` 12 位有符号立即数上限的完整组。每层形成 **108 个 scale16 burst**，覆盖 1,728 项，剩余 9 项保留单 scale 路径。

完整记录与 scale 分区排放，仅改变 doorbell 前的初始化写入顺序。每层流记录数由 3,561 降为 **1,941**，DTCM 流由 107,880 B 降为 **96,216 B**；59 个完整数据 burst16、1,765 条单完整记录及每层 **23,409 次**共享 SRAM 写事务保持不变。固件静态规模由 301 增至 **336 条指令**。

| 计时口径 | burst16 单层 | packed scale16 单层 | packed scale16 十二层 | 相对 burst16 收益 |
| --- | ---: | ---: | ---: | ---: |
| boot→doorbell | 165,395 | **154,280** | **1,851,360** | 单层减少 11,115 cycles／6.720276% |
| 首笔→末笔共享 SRAM 写跨度 | 165,369 | **154,253** | **1,851,036** | 单层减少 11,116 cycles |
| doorbell→done | 58,005 | **58,005** | **696,060** | 不变 |
| **boot→complete** | **223,413** | **212,298** | **2,547,576** | 单层／十二层均减少 4.975091% |

packed scale16 单层总耗时为 **1,415.320000 µs@150 MHz**，十二层总耗时为 **16.983840 ms**，相比 burst16 版再节省 **133,380 cycles／889.200 µs**。十二层状态为 `KWT1_12LAYER_RTL_PASS`，每层独立 Golden、E203 数值比较及 LN1／LN2 六项失配检查全部通过，输入哈希保持一致。审计按完整记录多重集合对拍十二层实际 DTCM 流与原始预载记录，地址、写掩码和全部 payload 均一致，结果为 `PASS`。

结果位于 `sim/results/kwt1_12layer_dtcm_scale16/summary.json`，独立审计位于同目录 `sysbus_preload_analysis.json`。本轮仍只修改 DTCM 流生成和 RV32 固件，未修改 AI Engine RTL，也未重新运行 DC，因此不宣称新的面积或功耗实测结果。

### 9.13 128 B 步长 strided-data16（2026-11-12）

新增 type 4，将剩余 MXFP8 数据中按 **128 B 固定目的步长**排列的 16 个完整 32 B 记录合并。记录头类型字段由 2 bit 扩为 **3 bit**，原 type 0／1／2／3 编码不变。type 4 的 512 B payload 在 DTCM 中连续存放，固件用 128 组固定偏移 `LW/SW` 写入 `0 … 15×128` 的目的地址，无组内循环或动态地址计算。

每层形成 **108 个 strided-data16 burst**，覆盖 1,728 条完整记录；保留原有 59 个连续数据 burst16 和 108 个 scale16 burst，最终只剩 **37 条单完整记录与 9 条单 scale**。总流记录数由 1,941 降为 **321**，DTCM 流由 96,216 B 降为 **89,736 B**，共享 SRAM 写入仍严格保持每层 **23,409 次**。固件静态规模由 336 增至 **596 条指令**。

| 计时口径 | packed scale16 单层 | strided-data16 单层 | strided-data16 十二层 | 相对 scale16 收益 |
| --- | ---: | ---: | ---: | ---: |
| boot→doorbell | 154,280 | **143,274** | **1,719,288** | 单层减少 11,006 cycles／7.133783% |
| 首笔→末笔共享 SRAM 写跨度 | 154,253 | **143,247** | **1,718,964** | 单层减少 11,006 cycles |
| doorbell→done | 58,005 | **58,005** | **696,060** | 不变 |
| **boot→complete** | **212,298** | **201,292** | **2,415,504** | 单层／十二层均减少 5.184222% |

strided-data16 单层总耗时为 **1,341.946667 µs@150 MHz**，十二层总耗时为 **16.103360 ms**，相比 scale16 版再节省 **132,072 cycles／880.480 µs**。十二层状态为 `KWT1_12LAYER_RTL_PASS`，每层独立 Golden、E203 数值比较及 LN1／LN2 六项失配检查全部通过，输入哈希保持一致。审计支持 3 bit 类型字段及 type 4 地址展开，十二层实际 DTCM 流与原始预载记录的地址、写掩码和全部 payload 按完整记录多重集合对拍一致，结果为 `PASS`。

结果位于 `sim/results/kwt1_12layer_dtcm_strided16/summary.json`，独立审计位于同目录 `sysbus_preload_analysis.json`。本轮仍只修改 DTCM 流生成和 RV32 固件，未修改 AI Engine RTL，也未重新运行 DC，因此不宣称新的面积或功耗实测结果。

### 9.14 AI Engine 顶层空闲门控与完整 E203 窗口功耗（2026-11-12）

在既有 MXE、Softmax、LN 算术核心、共享量化和 FFN1＋GELU 五域模块级门控之外，新增 `u_engine_idle_clk_gate`，由 `engine_clk` 驱动 AI Engine 内部子模块。唤醒条件覆盖 NICE、DMA、量化、MXE、Softmax、N6、FFN、E1 和描述符请求及 busy；`init_wr_valid` 也显式唤醒，因为 E203 固件写共享 SRAM 要经过 AI Engine 内部写仲裁器。保持窗口取 2 拍，避免每次 32-bit 固件写后长开 16 拍。对照宏 `ENCODER_DISABLE_TOP_IDLE_GATE` 仅用于关闭这一新增顶层门控，两版均保留原五域模块级门控。

十二层真实 E203 仿真逐层从 DTCM 固件搬运到共享 SRAM，再运行至 Encoder 完成。两版每层均为 **201,292 cycles**：其中 boot→doorbell 为 143,274 cycles，doorbell→done 为 58,005 cycles；十二层均为 **2,415,504 cycles／16.103360 ms**，吞吐率 **62.098841 task/s**。每层 23,409 次共享 SRAM 写事务不变，LN1／LN2 的 Y、Entry data、Entry scale 均逐位一致，功能周期没有变化。顶层时钟在完整 SAIF 窗口内开启 **63.704443%**、关闭 **36.295557%**。

功耗使用十二层真实 SAIF 注解＋DC 传播，两版均为含 `clock_network` 的完整 AI Engine 口径。E203 和 512 KiB 共享 SRAM 只形成真实时间窗口，不计其本体功耗；132 个 `RAMSP128X16` 与 8 个 `RAMTP128X16` 继续计入。

| 完整 E203 窗口指标 | 原五域门控 | 增加顶层空闲门控 | 变化 |
| --- | ---: | ---: | ---: |
| **平均总功耗** | **28.3009 mW** | **22.9476 mW** | **−5.3533 mW／−18.915653%** |
| 动态功耗 | 28.2066 mW | 22.8527 mW | −5.3539 mW |
| 泄漏功耗 | 94.7371 µW | 94.7571 µW | +0.0200 µW |
| register 组 | 22.6384 mW | 15.9687 mW | −6.6697 mW |
| 非时钟分布部分 | 27.8231 mW | 21.0745 mW | −6.7486 mW |
| clock_network 组 | 0.4778 mW | 1.8731 mW | +1.3953 mW |
| 单层平均能耗 | 37.981990 µJ | **30.797448 µJ** | −7.184541 µJ |
| **十二层总能耗** | **455.783878 µJ** | **369.569382 µJ** | **−86.214496 µJ** |

非时钟分布节省被 pre-CTS `clock_network` 组的增加部分抵消，净收益仍为 18.92%；该分项变化不作为布局后时钟树结论。能耗严格按 SAIF `DURATION=16,104.9252 µs` 计算，其中包含每层 10 个、十二层共 120 个复位周期，未从平均功耗窗口中静默剔除。

新网表完成增量 DRC 修复后，`max_transition`、`max_capacitance`、`min_capacitance` 余项均为 0，setup／hold 违例路径均为 0。总面积由 **1.038408799330 mm²** 变为 **1.038432100968 mm²**，仅增加 **23.301638 µm²／0.002244%**；`final_constraints.rpt` 中 Required 为 0 的 `max_leakage_power` 显示项与旧版一致，不属于本轮 DRC 或时序违例。

门控版 SAIF 直接用户注解率为 Nets **22.79%**、Ports **100%**、Pins **27.91%**，其余由 DC 传播／默认活动率处理，仍有未注解时序单元输出警告。结果为 SMIC40 HVT、TT／1.10 V／25 ℃、150 MHz 的 pre-layout 估算，不是 post-layout signoff，也未重新执行映射后门级功能仿真。

完整报告：`results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_e203_idle_gate/`；同窗口对照：`results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_e203_baseline/`。机器可读审计 `verification_summary.json` 状态为 `KWT1_12LAYER_E203_TOP_IDLE_GATE_POWER_AUDIT_PASS`，活动率输入哈希、逐层周期和功耗／能耗重算均已核查。
