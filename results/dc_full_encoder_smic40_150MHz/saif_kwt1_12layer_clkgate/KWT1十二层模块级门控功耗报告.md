# KWT-1 十二层模块级时钟门控功耗报告

## 1. 结论

在 2 MXE × 2 lane 的完整 Encoder 数据通路上，对 MXE、Softmax、LN、LN／GELU 共享量化域和 FFN1＋GELU 实施五组无毛刺模块级时钟门控后，十二层真实 KWT-1 RTL SAIF 对照结果为：

- **非时钟分布功耗：80.8167 mW → 59.6810 mW，减少 21.1357 mW／26.152639%。**
- **Total cell area：1.039156685091 mm² → 1.038089280126 mm²，变化 −0.001067404965 mm²／−0.102718%。** 门控单元自身有面积开销，总面积略降是本次 DC 全设计重新优化的净结果，不表示门控逻辑面积为负。
- 单层核心计算保持 **56,138 cycles／374.253333 µs@150 MHz**，E203 doorbell→done 保持 **58,005 cycles／386.7 µs**；十二层所有直接调度与 E203 周期逐项不变。
- 单层核心窗口的数据通路非时钟分布能耗由 **30.245919 µJ** 降为 **22.335813 µJ**，节省 **7.910106 µJ**。

这里的 **26.15% 是 pre-CTS 的非时钟分布功耗收益，不是包含时钟树的完整芯片功耗降幅，也不是完整 SoC 功耗降幅。**

## 2. 为什么采用非时钟分布对照口径

首轮将门控版 mapped DDC 与十二层 SAIF 直接交给 DC 后，顶层显示 **487.136 mW**。该结果不用于功耗收益结论，原因如下：

1. 原根时钟网络和五个新增门控时钟网络都经过 pre-layout 高扇出线负载估算；每个门控输出被作为独立的大规模时钟网络计价。
2. 原始门控版 `clock_network` 组达到 **427.4492 mW**，并出现 **−0.38096 mW** 的非物理负内部功耗项。
3. 根时钟网、五个生成时钟网分别施加理想网络设置后，DC 2018 仍在生成的层次报告中保留门控网线负载功耗。因此不能仅看层次报告的顶层 Total。

最终两版统一采用 DC 直接汇总的以下 Power Group：

```text
memory + register + combinational + sequential + io_pad + black_box
```

即 `power_non_clock_saif.rpt` 的 Total。寄存器、组合逻辑和 132＋8 个已计价 SRAM 宏仍使用十二层真实 SAIF 及 DC 传播活动率；只排除尚未 CTS 的时钟分布网络。原始 487.136 mW 报告保留作问题证据，不删除、不冒充有效总功耗。

## 3. 功耗对比

| 非时钟分布分项 | 未门控 | 五域门控 | 变化 |
| --- | ---: | ---: | ---: |
| Cell Internal Power | 76.7139 mW | 55.5731 mW | −21.1408 mW |
| Net Switching Power | 4.0091 mW | 4.0146 mW | +0.0055 mW |
| Cell Leakage Power | 94.4097 µW | 94.3936 µW | −0.0161 µW |
| Total Dynamic Power | 80.7230 mW | 59.5877 mW | −21.1353 mW |
| **非时钟分布 Total** | **80.8167 mW** | **59.6810 mW** | **−21.1357 mW／−26.152639%** |

DC 的组 Total 使用未舍入的内部数据，打印出的 Dynamic、Leakage 与 Total 可能存在约 0.001 mW 的显示精度差，比较统一采用组 Total。Switching 小幅增加来自重新综合后的净网变化；主要收益来自寄存器和 SRAM 的 Internal Power 下降。

### 3.1 主要模块贡献

下表从相同理想时钟设置的层次报告提取；门控版 LN／Softmax 已扣除各自独立列出的门控时钟网络行。数值为报告显示精度，分项差之和与顶层差可能有少量舍入差。

| 模块 | 未门控 Total | 门控后非门控网络部分 | 减少 |
| --- | ---: | ---: | ---: |
| Softmax（含保留根时钟的共享 S Vector／MXE 输出选择） | 14.158 mW | 约 5.090 mW | 约 9.068 mW |
| FFN1＋GELU | 8.404 mW | 2.148 mW | 6.256 mW |
| LN 核心＋共享 Block Buffer／Entry Packer | 6.230 mW | 约 2.407 mW | 约 3.823 mW |
| MXE＋AB／WB | 36.235 mW | 34.205 mW | 2.030 mW |

Softmax 的共享 S Vector FIFO 和 MXE 输出选择继续服务 Q／K／V、LN 和 GELU，没有被 `softmax_busy` 错关；其功耗仍保留在门控后结果中。

## 4. 五个时钟域的真实开启比例

以下比例直接解析十二层合并 SAIF 中各 `encoder_module_clk_gate` 的 `clock_enabled`，不是根据调度周期估算。

| 门控域 | 开启时间占比 | 关断时间占比 |
| --- | ---: | ---: |
| MXE＋AB／WB | 91.854902% | 8.145098% |
| Softmax tile-max／S2／Entry Packer | 8.901882% | **91.098118%** |
| LN 算术核心 | 30.417919% | **69.582081%** |
| LN／GELU 共享 Block Buffer／Entry Packer | 32.223823% | **67.776177%** |
| FFN1＋GELU | 22.257175% | **77.742825%** |

门控模块采用低电平透明使能锁存和 16 拍排空保持。保持计数器使用根时钟，避免固定流水线在中间空拍或最后一次可见活动后被提前关断。

## 5. 功能、周期与能耗

### 5.1 周期不变

| 计时口径 | 单层未门控 | 单层门控后 | 十二层门控后累计 |
| --- | ---: | ---: | ---: |
| 直接调度核心 | 56,138 cycles | 56,138 cycles | 673,656 cycles |
| 含初始 X／Wq | 56,797 cycles | 56,797 cycles | 681,564 cycles |
| E203 doorbell→done | 58,005 cycles | 58,005 cycles | 696,060 cycles |
| E203 core | 57,335 cycles | 57,335 cycles | 688,020 cycles |
| E203 boot→complete | 58,028 cycles | 58,028 cycles | 696,336 cycles |

十二层逐层 direct 独立 Golden 与真实 E203 回归均通过。十二份 SAIF 运行摘要与门控回归完全一致，每层 `ln2_y_q88.hex`、`ln2_entry_data.hex`、`ln2_entry_scale.hex` 均逐位一致。

### 5.2 单层能耗

| 时间窗口 | 未门控 | 门控后 | 节省 |
| --- | ---: | ---: | ---: |
| 核心 374.253333 µs | 30.245919 µJ | 22.335813 µJ | 7.910106 µJ |
| E203 窗口 386.7 µs | 31.251818 µJ | 23.078643 µJ | 8.173175 µJ |

能耗＝非时钟分布平均功率×对应时间窗口。E203 窗口一行仅用于统一时间口径，**不包含 E203 自身功耗和 512 KiB 共享 SRAM 功耗**；时钟树能耗也不包含，需 CTS 后另行评估。

## 6. 面积、存储与时序

| 面积组成 | 未门控（mm²） | 门控后（mm²） | 变化（mm²） |
| --- | ---: | ---: | ---: |
| 组合逻辑 | 0.365599871723 | 0.363804690882 | −0.001795180841 |
| 非组合逻辑 | 0.281363945204 | 0.282091721080 | +0.000727775876 |
| SRAM／黑盒宏 | 0.392192868164 | 0.392192868164 | 0 |
| **Total cell area** | **1.039156685091** | **1.038089280126** | **−0.001067404965／−0.102718%** |

- `RAMSP128X16`：132 个，不变；`RAMTP128X16`：8 个，不变。
- 五个生成时钟均存在于 `clocks.rpt`，周期均为 6.667 ns。
- QoR 中 setup WNS／TNS／违例路径为 0.00／0.00／0；hold 也为 0.00／0.00／0。
- 仍有 6 条 max-transition 报告项，且当前为 pre-layout，不能据此宣称完整时序或 DRC signoff。

## 7. SAIF 覆盖率与结果边界

| 对象 | 门控版直接用户注解 | 覆盖率 | 其余主要处理 |
| --- | ---: | ---: | --- |
| Nets | 67,490／296,621 | 22.75% | DC propagated 77.24%，default 0.01% |
| Ports | 5,869／5,869 | 100.00% | 无 |
| Pins | 301,981／1,067,578 | 28.29% | DC propagated 71.62%，default 0.09% |

报告保留 `PWR-415` 未注解时序单元输出警告。门控时钟还存在 `PWR-12`：DC 推导的 50% 时钟静态概率与真实门控 SAIF 不一致，报告明确采用 SAIF 注解值。因此准确表述仍为：**十二层真实 SAIF 直接注解＋DC 传播的活动率功耗分析，不是全节点直接实测。**

统一条件：SMIC40 HVT、TT／1.10 V／25 ℃、150 MHz、pre-layout。结果不包含 E203／任务序列器和零功耗黑盒的 512 KiB 共享 SRAM；132 个 `RAMSP128X16` 与 8 个 `RAMTP128X16` 计入。

## 8. 文件索引与审计

- 主对照结果：`../saif_kwt1_12layer_clkgate_ideal_clock/reports/power_non_clock_saif.rpt`
- 未门控同口径结果：`../saif_kwt1_12layer_ideal_clock/reports/power_non_clock_saif.rpt`
- 门控版 SAIF 注解：`../saif_kwt1_12layer_clkgate_ideal_clock/reports/saif_annotation_hier.rpt`
- 门控活动率审计：`clkgate_activity_audit.json`
- 原始异常功耗证据：`reports/power_saif.rpt`、`reports/power_hier_saif.rpt`
- 综合面积／时序：`../run_clkgate_20261110_150800/reports/`
- 十二层活动率合并：`activity_merge_manifest.json`
- 机器可读审计：`verification_summary.json`
- 审计脚本：`tools/audit_clkgate_saif_power.py`

独立审计状态：**KWT1_12LAYER_CLKGATE_POWER_AUDIT_PASS**。
