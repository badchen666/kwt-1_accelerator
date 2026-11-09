# 当前 AI Engine 完整 Encoder 顶层 DC 面积报告

## 1. 结论

在 **SMIC40 HVT、TT／1.10 V／25 ℃、6.667 ns（约 150 MHz）、pre-layout** 条件下，`dma_parallel_top` 当前完整单层 Encoder 连续化版本的 DC 结果为：

> **Total cell area＝2,111,763.295624 µm²＝2.111763295624 mm²。**

其中，标准单元面积为 **1.327377559296 mm²**，已计价的 SRAM 宏面积为 **0.784385736328 mm²**。

本次结果覆盖 4-MXE、DMA、通用量化器、Softmax、两次 `残差＋LayerNorm`、FFN1／FFN2 数据通路、真实 GELU RTL、共享 S Vector／Block Buffer 与 Entry Packer，以及 FFN1 Q8.8 和 G_hi 共享 SRAM 中转控制。**不包含 512 KiB 共享 SRAM 的宏面积，也不包含未例化的 E203。** 因此，它不是完整 SoC 面积，也不是布局布线后的最终芯片面积。

相对上一版 `run_20261108_214022`，Total cell area 增加 **0.012431243676 mm²（0.592152%）**，落在改造前预估的 **2.110～2.117 mm²** 区间内。增量主要来自 FFN1_hi／FFN2_hi 连续化新增的 Entry 串行缓冲、计数器和读写控制，SRAM 宏面积不变。

- 运行批次：`run_20261109_021910`
- DC 版本：O-2018.06-SP1
- 运行状态：`passed`

## 2. 综合范围与配置

| 项目 | 设置 |
| --- | --- |
| 顶层 | `dma_parallel_top` |
| 文件清单 | `filelists/encoder_full.f` |
| 编译宏 | `SYNTHESIS USE_ACC ENCODER_N6 ENCODER_FULL ENCODER_GELU_RTL MXFP8_USE_SMIC40_SRAM SOFTMAX_USE_SMIC40_SRAM` |
| LayerNorm 配置 | 默认 8 lane、单 LUT rsqrt、II＝1；未启用 LANE4／II8／X4 |
| GELU 配置 | Q8.8 输入、LUT512／Q20、8 lane、II＝1，真实 RTL |
| FFN1／G_hi 中转 | 低半 2×2 KiB、高半 9×2 KiB Q8.8 spill；G_hi 为 72×512 B 地址步长，均使用共享 SRAM，无私有 SRAM 宏 |
| 工艺／标准单元 | SMIC40，`SCC40NLL_VHSC40_HVT` |
| PVT | TT，1.10 V，25 ℃ |
| 时钟 | 6.667 ns，约 150 MHz |
| 编译命令 | `compile_ultra -no_autoungroup` |
| 阶段 | Pre-layout、理想时钟，无布局布线寄生参数 |
| 共享 SRAM | `u_r2/u_shared_sram` 保留为零面积黑盒，行为数组不计入综合面积 |
| E203 | 顶层未例化，不计入面积 |

本次唯一未解析引用为 `shared_sram_512kbyte`，位置在 `encoder_e1_dma_r2_top`，按既定口径排除。关键集成实例均唯一存在：`u_mxe`、`u_softmax`、`u_n6_stream`、`u_n6_ln`、`u_ffn1_gelu`、`u_shared_sram` 各 1 个。

## 3. 总面积分解

DC 报告原始单位为 µm²。

| 组成 | 面积（µm²） | 面积（mm²） |
| --- | ---: | ---: |
| 组合逻辑 | 781,502.472600 | 0.781502472600 |
| 非组合逻辑 | 545,875.086696 | 0.545875086696 |
| **标准单元合计** | **1,327,377.559296** | **1.327377559296** |
| 宏／黑盒（已计价 SRAM 宏） | 784,385.736328 | 0.784385736328 |
| **Total cell area** | **2,111,763.295624** | **2.111763295624** |

报告中的 `Net Interconnect area` 和 `Total area` 为 `undefined`，因为当前流程没有 wire-load／互连面积数据。这里采用的是 DC 的 **Total cell area**，不能将其解释为最终 die area。

## 4. 与上一版完整 Encoder 的直接对比

上一版批次为 `run_20261108_214022`，使用相同工艺、时钟、编译命令和面积排除口径。

| 对比项 | 上一版 | 当前连续化版本 | 变化 |
| --- | ---: | ---: | ---: |
| 组合逻辑（mm²） | 0.776210136670 | **0.781502472600** | ＋0.005292335930 |
| 非组合逻辑（mm²） | 0.538736178950 | **0.545875086696** | ＋0.007138907746 |
| 标准单元面积（mm²） | 1.314946315620 | **1.327377559296** | ＋0.012431243676，**＋0.945380%** |
| 已计价 SRAM 宏面积（mm²） | 0.784385736328 | **0.784385736328** | 0 |
| **Total cell area（mm²）** | **2.099332051948** | **2.111763295624** | **＋0.012431243676，＋0.592152%** |
| DC 报告总 cells | 569,360 | **573,893** | ＋4,533 |

其中组合 cells 增加 3,355，时序 cells 增加 1,178；其余差异来自宏统计及映射结果。`u_ffn1_gelu` 层次面积由 **0.1439588816 mm²** 增至 **0.1566403781 mm²**，增加 **0.0126814965 mm²**，是主要增量来源。其他模块存在少量映射波动，因此该层次增量与全顶层净增量不完全相等。

这次对比隔离的是高半段连续化及配套控制改造，不应把全部面积差归因于某一个寄存器或某一种单元。

## 5. 主要层次面积

以下为 `area_hier.rpt` 的层次绝对面积；各层次包含其子层次和所属宏，不能再与总面积重复相加。

| 层次 | 面积（mm²） | 占总面积 | 说明 |
| --- | ---: | ---: | --- |
| `u_mxe` | 1.2127373102 | 57.4% | 4-MXE、权重／Activation 复用 Buffer 及内部逻辑 |
| `u_softmax` | 0.3009674392 | 14.3% | Softmax 数据通路及共享 S Vector／Exp FIFO 宏 |
| `u_n6_ln` | 0.1762590481 | 8.3% | 共享 LayerNorm／GELU 后段、双 Block Buffer 与 Entry Packer |
| `u_ffn1_gelu` | 0.1566403781 | 7.4% | FFN1 Q8.8 spill、DMA 回读、G_hi 串行化和 GELU 流式包装 |
| `u_ffn1_gelu/u_chain` | 0.0481369555 | 2.3% | FFN1 bias＋GELU 数值核心，属于上一项的子层次 |
| `u_ffn1_gelu/u_chain/gelu` | 0.0417855140 | 2.0% | 8 lane GELU RTL，属于上一项的子层次 |
| `u_n6_stream` | 0.0978683170 | 4.6% | `AWc／FFN2→bias＋X→LN` 流式调度 |
| `u_quantizer` | 0.0483173037 | 2.3% | 通用量化器 |
| `u_r2` | 0.0284458268 | 1.3% | DMA 核心及共享 SRAM 适配，不含共享 SRAM 宏面积 |
| `u_weight_adapter` | 0.0239680893 | 1.1% | 权重 Buffer 适配器 |
| `u_activation_adapter` | 0.0239671317 | 1.1% | Activation Buffer 适配器 |
| `u_n6_writeback` | 0.0120877848 | 0.6% | LN 输出写回逻辑 |

最差 setup 路径位于 MXE 累加器：起点为 `u_mxe/.../stream_acc/acc_sum_reg[1]`，终点为 `u_mxe/.../stream_acc/overflow_sticky_reg`，共 69 级逻辑，关键路径长度为 6.53 ns。完整层次路径见 `reports/timing_max.rpt`。

## 6. SRAM 宏完整性

| 宏／黑盒 | 数量 | 面积处理 |
| --- | ---: | --- |
| `RAMSP128X16` | **264** | 全部计入；2 类复用 Buffer × 2 Bank × 66 宏 |
| `RAMTP128X16` | **16** | 全部计入；共享 S Vector Buffer 8 个＋Exp FIFO 8 个 |
| 已知工艺宏合计 | **280** | 合计 0.784385736328 mm² |
| FFN1 spill／G_hi 私有宏 | **0** | 只占用共享 SRAM 地址空间 |
| `shared_sram_512kbyte` | 1 | 零面积未解析黑盒，明确排除 |
| E203 | 0 | 未例化 |

16 个 `RAMTP128X16` 中没有为 LayerNorm 或 GELU 再复制第二套 S Vector Buffer。当前宏数量和宏面积与上一版相同，FFN1_hi 连续化和 G_hi 中转均未增加私有 SRAM 宏。

## 7. 时序与设计规则状态

| 检查项 | 当前结果 | 判定 |
| --- | --- | --- |
| 主时钟 setup | WNS＝0.00 ns，TNS＝0.00 ns，0 条违例 | **MET** |
| 主时钟关键路径 | 69 级逻辑，6.53 ns | 满足 6.667 ns 约束 |
| `softmax_sram_write` setup | slack＝＋2.79 ns，0 条违例 | **MET** |
| Hold | 8 条，TNS 约 −0.01 ns，报告显示 WNS 为 −0.00 ns | 尚有微小余项 |
| Max-transition | 13 条网络，总 slack −0.05 | 尚有余项 |
| Max-capacitance | 0 条 | 通过该项 |
| Min-capacitance | 29 条显示精度级余项，总计 −0.01 | 需后续清理／核查 |

8 条 hold 余项集中在 RAMSP 数据输入附近，报告显示 `0.00 (VIOLATED: increase significant digits)`。max-transition 和 min-capacitance 也包含需要增加有效位数才能进一步区分的微小余项。

**结论仅限“pre-layout 150 MHz setup 已收敛”。上述 hold／transition／min-capacitance 余项尚未清理，且当前没有布局布线寄生参数，因此不能宣称完整时序或设计规则 signoff。**

## 8. 功能回归证据

最终源码使用真实 KWT-1 第 0 层权重和真实 `sample00_down` 输入，重新执行完整单层 Encoder＋独立整数 Golden，结果为：

| 指标 | 结果 |
| --- | ---: |
| Attention＋AWc＋残差 1＋LN1 | 7,993 cycles |
| FFN1＋spill＋bias＋GELU RTL＋G 量化／回载 | 5,610 cycles |
| FFN2＋残差 2＋LN2 | 3,309 cycles |
| **完整单层核心** | **16,912 cycles／112.746667 µs@150 MHz** |
| 含初始 X／Wq 并行装载 | **17,571 cycles／117.140000 µs@150 MHz** |
| 全部已比较数值项目 | **0 失配** |
| 共享 SRAM 核心读／写流量 | 243,776／201,864 B |
| 共享 SRAM 峰值读／写 | 32／32 B/cycle |
| FFN1 spill／G_hi 私有 SRAM 宏 | 0 |

标准回归输出 `FULL_ENCODER_INDEPENDENT_GOLDEN_PASS` 和 `ENCODER_REGRESSION_PASS`。当前结果仍是第 0 层、单个真实输入的行为级逐周期 RTL 回归，不是 12 层端到端硬件回归，也不是物理实现 signoff。

## 9. 复现与证据位置

远程工程：

```text
/home/user005/work/full_encoder_dc/encoder_top_continuous
```

本次远程运行目录：

```text
/home/user005/work/full_encoder_dc/encoder_top_continuous/results/dc_full_encoder_smic40_150MHz/run_20261109_021910
```

本地报告目录：

```text
D:\WorkSpace\transformer_asic\encoder_top\results\dc_full_encoder_smic40_150MHz\run_20261109_021910
```

复现脚本：

```bash
cd /home/user005/work/full_encoder_dc/encoder_top_continuous
bash syn/dc/run_full_encoder_dc_150mhz.sh
```

关键证据文件：

- `result.txt`：DC 返回状态；
- `manifest.env`：顶层、宏、PVT、时钟和排除范围；
- `reports/area.rpt`：总面积；
- `reports/area_hier.rpt`：层次面积；
- `reports/qor.rpt`：setup／hold、面积和设计规则摘要；
- `reports/timing_max.rpt`：最差 setup 路径；
- `reports/final_constraints.rpt`：设计规则及微小 hold 余项；
- `reports/integration_accounting.rpt`：关键集成实例；
- `reports/memory_accounting.rpt`：宏数量、spill 宏数量和共享 SRAM 排除口径；
- `sim/results/encoder_full/summary.json`：完整 Encoder 周期和协议统计；
- `sim/results/encoder_full/independent_numeric_check.json`：独立整数 Golden 检查。
