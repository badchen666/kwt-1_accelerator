# KWT-1 十二层模块级门控完整功耗报告

## 1. 最终结论

在 2 MXE × 2 lane 的完整 Encoder 数据通路上，对 MXE、Softmax、LN、LN／GELU 共享量化域和 FFN1＋GELU 实施五组无毛刺模块级时钟门控后，采用十二层真实 KWT-1 RTL SAIF，并在两版网表中**完整计入时钟网络功耗**，得到：

- **AI Engine 总功耗：84.0208 mW → 62.4336 mW，减少 21.5872 mW／25.692686%。**
- 其中时钟网络功耗：**3.2041 mW → 2.7526 mW，减少 0.4515 mW／14.091320%**。
- 非时钟分布部分：80.8167 mW → 59.6810 mW，减少 21.1357 mW／26.152639%。
- **Total cell area：1.039156685091 mm² → 1.038089280126 mm²，变化 −0.102718%。**
- 单层核心计算保持 **56,138 cycles／374.253333 µs@150 MHz**，E203 doorbell→done 保持 **58,005 cycles／386.7 µs**；十二层所有直接调度与 E203 周期逐项不变。
- **单层完整能耗：32.490843 µJ → 24.143073 µJ；十二层完整能耗：389.890120 µJ → 289.716877 µJ。**
- 十二层完整推理吞吐率为 **215.498664 task/s**。

这里的“完整”指**当前 AI Engine 的完整功耗边界，包括 clock_network**，不再排除时钟网络。按照确定的统计要求，E203、任务序列器和 512 KiB 共享 SRAM 不计入；132 个 `RAMSP128X16` 与 8 个 `RAMTP128X16` 计入。

## 2. 时钟网络模型修正

### 2.1 原结果为什么异常

DC 默认 `high_fanout_net_threshold=1000`、`high_fanout_net_pin_capacitance=1`。当时钟网负载数达到简化模型门限时，DC 不采用真实负载，而使用固定扇出和合成电容进行时序估算。该模型不能直接作为功耗模型。

诊断报告明确显示，未修正的门控版六条时钟网全部被赋予 **1000 pF** 虚拟负载：

| 时钟网 | 原诊断负载 | 原诊断翻转率 | 原诊断 Switching |
| --- | ---: | ---: | ---: |
| `clk` | 1000 pF | 0.3000 | 181.4909 mW |
| `mxe_clk` | 1000 pF | 0.2756 | 166.7083 mW |
| `u_n6_ln/shared_quant_clk` | 1000 pF | 0.0967 | 58.4833 mW |
| `u_n6_ln/ln_core_clk` | 1000 pF | 0.0912 | 55.2058 mW |
| `ffn1_clk` | 1000 pF | 0.0668 | 40.3948 mW |
| `u_softmax/softmax_compute_clk` | 1000 pF | 0.0267 | 16.1561 mW |

因此原门控版 **487.136 mW** 是虚拟高扇出负载造成的失真结果。原未门控版 **171.730 mW** 同样采用高扇出简化模型，不能继续作为最终总功耗基线。

### 2.2 修正方法

两版 mapped DDC 使用完全一致的流程：

1. 读取 DDC 前设置 `high_fanout_net_threshold=0`，禁止高扇出简化负载。
2. 使用相同 SMIC40 HVT、SRAM 库、SDC 和十二层真实 SAIF。
3. 由 `report_power` 按完整引脚电容和 wire-load 计算功耗。
4. 保留 `clock_network` 分组，不设置理想时钟、不删除任何时钟分布功耗。
5. 检查时钟负载、分组功耗、总功耗和能耗恒等式。

当前 DC 2018 非拓扑模式不支持 `extract_rc`，最终脚本已移除该无效命令；负载变化由报告中的实际 Net Load 直接验证。两版最终日志均无 Error，并通过 `FULL_CLOCK_SAIF_POWER_PASS`。

### 2.3 修正后的时钟负载

| 时钟网 | 完整负载 | SAIF 翻转率 | Net Switching |
| --- | ---: | ---: | ---: |
| 未门控 `clk` | 33.654 pF | 0.3000 | 6.1079 mW |
| 门控后根 `clk` | 12.064 pF | 0.3000 | 2.1895 mW |
| `mxe_clk` | 5.842 pF | 0.2756 | 0.9740 mW |
| `ffn1_clk` | 5.457 pF | 0.0668 | 0.2204 mW |
| `u_softmax/softmax_compute_clk` | 6.690 pF | 0.0267 | 0.1081 mW |
| `u_n6_ln/shared_quant_clk` | 1.773 pF | 0.0967 | 0.1037 mW |
| `u_n6_ln/ln_core_clk` | 1.849 pF | 0.0912 | 0.1021 mW |

门控后六条时钟网合计负载 **33.675 pF**，与未门控根时钟的 **33.654 pF** 基本一致，说明负载被拆分到根时钟和门控时钟，而不是重复复制。正式总功耗采用 Power Group 的 `clock_network` 与全部其他分组之和；Net 专项报告用于检查负载和活动率，不与 Power Group 混合计算。

## 3. 完整功耗对比

| 完整 AI Engine 分项 | 未门控 | 五域门控 | 变化 |
| --- | ---: | ---: | ---: |
| Cell Internal Power | 76.7245 mW | 55.5833 mW | −21.1412 mW |
| Net Switching Power | 7.2022 mW | 6.7566 mW | −0.4456 mW |
| Cell Leakage Power | 94.7405 µW | 94.7232 µW | −0.0173 µW |
| Total Dynamic Power | 83.9268 mW | 62.3399 mW | −21.5869 mW |
| **完整 Total** | **84.0208 mW** | **62.4336 mW** | **−21.5872 mW／−25.692686%** |

DC 使用未舍入的内部数据计算 Total，打印出的 Dynamic、Leakage 与 Total 可能存在微小显示精度差，比较统一采用分组 Total。

### 3.1 Power Group 拆解

| Power Group | 未门控 | 门控后 | 减少 |
| --- | ---: | ---: | ---: |
| memory | 21.1916 mW | 19.4711 mW | 1.7205 mW |
| clock_network | 3.2041 mW | 2.7526 mW | 0.4515 mW |
| register | 51.9683 mW | 32.5695 mW | 19.3988 mW |
| combinational | 7.6568 mW | 7.6404 mW | 0.0164 mW |
| **Total** | **84.0208 mW** | **62.4336 mW** | **21.5872 mW** |

黑盒、I/O 和 additional sequential 组为零。主要收益来自寄存器时钟触发活动减少，存储宏和时钟网络也有实际下降。

## 4. 五个时钟域的真实开启比例

以下比例直接解析十二层合并 SAIF 中各 `encoder_module_clk_gate` 的 `clock_enabled`：

| 门控域 | 开启时间占比 | 关断时间占比 |
| --- | ---: | ---: |
| MXE＋AB／WB | 91.854902% | 8.145098% |
| Softmax tile-max／S2／Entry Packer | 8.901882% | **91.098118%** |
| LN 算术核心 | 30.417919% | **69.582081%** |
| LN／GELU 共享 Block Buffer／Entry Packer | 32.223823% | **67.776177%** |
| FFN1＋GELU | 22.257175% | **77.742825%** |

门控模块采用低电平透明使能锁存和 16 拍排空保持。保持计数器使用根时钟，避免固定流水线在中间空拍或最后一次可见活动后被提前关断。Softmax 的共享 S Vector 和 MXE 输出选择继续服务 Q／K／V、LN 和 GELU，因此仍走根时钟，没有被错误关闭。

## 5. 周期、吞吐率与完整能耗

### 5.1 周期不变

| 计时口径 | 单层未门控 | 单层门控后 | 十二层门控后累计 |
| --- | ---: | ---: | ---: |
| 直接调度核心 | 56,138 cycles | 56,138 cycles | 673,656 cycles |
| 含初始 X／Wq | 56,797 cycles | 56,797 cycles | 681,564 cycles |
| E203 doorbell→done | 58,005 cycles | 58,005 cycles | 696,060 cycles |
| E203 core | 57,335 cycles | 57,335 cycles | 688,020 cycles |
| E203 boot→complete | 58,028 cycles | 58,028 cycles | 696,336 cycles |

十二层逐层 direct 独立 Golden 与真实 E203 回归均通过。十二份 SAIF 运行摘要与门控回归完全一致，每层 `ln2_y_q88.hex`、`ln2_entry_data.hex`、`ln2_entry_scale.hex` 均逐位一致。

### 5.2 完整能耗

| 时间窗口 | 未门控 | 门控后 | 节省 |
| --- | ---: | ---: | ---: |
| 单层核心 374.253333 µs | 31.445064 µJ | **23.365983 µJ** | 8.079082 µJ |
| 单层 E203 窗口 386.7 µs | 32.490843 µJ | **24.143073 µJ** | 8.347770 µJ |
| **十二层 4.6404 ms** | **389.890120 µJ** | **289.716877 µJ** | **100.173243 µJ** |

能耗＝完整 AI Engine 平均功率×对应时间窗口。十二层完整推理时延为 4.6404 ms，因此吞吐率为：

\[
\text{Throughput}=\frac{150{,}000{,}000}{696{,}060}=215.498664\ \text{task/s}
\]

E203 和任务序列器只用于计时，不计入其自身功耗；512 KiB 共享 SRAM 也不计入功耗。

## 6. 面积、存储与时序

| 面积组成 | 未门控（mm²） | 门控后（mm²） | 变化（mm²） |
| --- | ---: | ---: | ---: |
| 组合逻辑 | 0.365599871723 | 0.363804690882 | −0.001795180841 |
| 非组合逻辑 | 0.281363945204 | 0.282091721080 | +0.000727775876 |
| SRAM／黑盒宏 | 0.392192868164 | 0.392192868164 | 0 |
| **Total cell area** | **1.039156685091** | **1.038089280126** | **−0.001067404965／−0.102718%** |

门控单元自身有面积开销，总面积略降是 DC 全设计重新优化的净结果，不表示门控逻辑面积为负。

- `RAMSP128X16`：132 个，不变；`RAMTP128X16`：8 个，不变。
- 五个生成时钟均受 6.667 ns 约束。
- QoR 中 setup／hold 违例路径均为 0。
- 仍有 6 条 max-transition 报告项，且当前为 pre-layout，不能据此宣称完整时序或 DRC signoff。

## 7. SAIF 覆盖率与结果边界

| 对象 | 门控版直接用户注解 | 覆盖率 | 其余主要处理 |
| --- | ---: | ---: | --- |
| Nets | 67,490／296,621 | 22.75% | DC propagated 77.24%，default 0.01% |
| Ports | 5,869／5,869 | 100.00% | 无 |
| Pins | 301,981／1,067,578 | 28.29% | DC propagated 71.62%，default 0.09% |

报告保留 `PWR-415` 未注解时序单元输出警告。门控时钟的 `PWR-12` 明确表示采用真实 SAIF 注解值，而不是推导的 50% 时钟静态概率。因此准确表述为：**十二层真实 SAIF 直接注解＋DC 传播的活动率功耗分析，不是全节点直接实测。**

统一条件：SMIC40 HVT、TT／1.10 V／25 ℃、150 MHz、pre-layout。当前结果已计入完整 `clock_network` 的引脚电容与 wire-load 估算，但尚未经过 CTS，因此不是布局后真实时钟树 signoff 功耗。

## 8. 文件索引与审计

- 门控后完整功耗：`../saif_kwt1_12layer_clkgate_complete_clock/reports/power_complete_groups_saif.rpt`
- 未门控完整功耗：`../saif_kwt1_12layer_complete_clock/reports/power_complete_groups_saif.rpt`
- 门控后时钟负载：`../saif_kwt1_12layer_clkgate_complete_clock/reports/clock_nets_power.rpt`
- 未门控时钟负载：`../saif_kwt1_12layer_complete_clock/reports/clock_nets_power.rpt`
- 完整功耗审计：`../saif_kwt1_12layer_clkgate_complete_clock/verification_summary.json`
- 分析脚本：`syn/dc/scripts/report_full_encoder_saif_complete_clock.tcl`
- 审计脚本：`tools/audit_clkgate_complete_clock_power.py`
- 综合面积／时序：`../run_clkgate_20261110_150800/reports/`
- 原异常诊断证据：`reports/`、`../saif_kwt1_12layer_clkgate_clock_diagnostic/`

独立审计状态：**KWT1_12LAYER_COMPLETE_CLOCK_POWER_AUDIT_PASS**。

## 9. DRC 修复后的最终更新（2026-11-11）

第 6 节所述 6 条 `max_transition` 已在后续增量修复中清零；同时，共享 SRAM 黑盒接口的 29 条 `min_capacitance` 已通过真实宏输入引脚电容的 Liberty 边界模型清零，最终 `max_capacitance` 也为 0。setup／hold 违例路径和 TNS 均为 0，最差 setup WNS 为 +0.000016 ns，最差 hold WNS 为 +0.049184 ns。

| 最终指标 | 门控基线 | DRC 修复后 |
| --- | ---: | ---: |
| Total cell area | 1.038089280126 mm² | **1.038408799330 mm²** |
| 十二层完整 SAIF 功耗 | 62.4336 mW | **61.3499 mW** |
| 十二层完整能耗 | 289.716877 µJ | **284.688076 µJ** |
| 十二层周期／延迟 | 696060 cycles／4.6404 ms | 不变 |

修复未修改 RTL 数据通路或放松约束。最终报告：`../DRC修复与十二层SAIF功耗复核报告.md`；最终 DRC 批次：`../run_clkgate_drc_20261111_175906/`；最终功耗批次：`../saif_kwt1_12layer_clkgate_drc_20261111_175906/`。新映射网表尚未重新执行门级功能仿真，以上仍为 pre-layout 结果。
