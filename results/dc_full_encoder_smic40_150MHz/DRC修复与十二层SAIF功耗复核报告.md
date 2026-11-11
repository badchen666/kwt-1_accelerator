# 2×2 ICG 版本 DRC 修复与十二层 SAIF 功耗复核报告

## 1. 验收结论

本次仅对映射网表执行增量综合修复，没有修改 GELU、量化器、MXE 或其他算子的 RTL 数据通路，也没有放宽 `max_transition`、`max_capacitance`、`min_capacitance` 或时钟约束。

最终运行目录：

```text
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906
```

验收结果：

- `max_transition`：0 条违例。
- `max_capacitance`：0 条违例。
- `min_capacitance`：0 条违例。
- setup：0 条违例，TNS = 0，最差 WNS = `+0.000016 ns`。
- hold：0 条违例，TNS = 0，最差 WNS = `+0.049184 ns`。
- 十二层完整时钟网络 SAIF 功耗：`61.3499 mW`。
- 十二层延迟仍为 `696060 cycles = 4.6404 ms @ 150 MHz`，对应能耗 `284.688076 µJ`。

**本次 DRC 修复验收通过。** 该结论适用于 SMIC40 HVT、TT／1.10 V／25 ℃、150 MHz 的 pre-layout 映射网表，不等同于 post-layout 物理签收。

## 2. 根因与修复方法

### 2.1 原有转换时间违例

基线有 6 条 `max_transition` 违例，涉及：

- GELU 复位高扇出网络；
- 量化器组合逻辑网络；
- MXE 寄存器使能网络。

通过 `compile_ultra -incremental -no_autoungroup` 调整驱动与网络实现。中间轮次曾出现两条 MXE 高扇出使能网络的转换时间／最大电容违例，第二轮增量修复后全部清零。

### 2.2 SRAM 最小电容违例不能靠普通 `set_load` 修复

基线的 29 条 `min_capacitance` 违例均位于共享 SRAM 黑盒接口：28 条地址网络和 1 条写使能网络。黑盒未链接时，接口被识别为 `Inout Pin`，输入电容为 0。

普通 `set_load` 在该 DC 版本中只能为内部网络添加线电容注记，不能作为 `min_capacitance` 检查所需的引脚电容；增量编译还会移除部分注记。因此改为链接接口专用 Liberty 黑盒模型，使对应端口被识别为真实 `Input Pin` 并携带输入电容。

模型来源：赛题公共库 `RAMSP4096X16` 的 TT／1.10 V／25 ℃ Liberty 数据。

| 边界 | 建模值 |
|---|---:|
| `r1_addr[0:14]`、`w1_addr[0:14]`，共 30 条地址网络 | `0.001818 pF/条`，来自 `bus(A)` |
| `w0_en` | `0.002070 pF`，来自 `pin(CEN)` |

地址总线实际为 15 位。基线最小电容报告只列出 `addr[1:14]` 的 28 条网络，但物理边界模型仍覆盖全部 30 条地址网络。

该模型只描述边界输入电容，共享 SRAM 单元面积设为 0；它不是完整的多 SRAM 宏聚合负载或共享 SRAM 物理实现。

## 3. 修复前后对比

| 指标 | 基线 | 修复后 | 变化 |
|---|---:|---:|---:|
| `max_transition` 违例网络数 | 6 | 0 | −6 |
| `max_capacitance` 违例网络数 | 0 | 0 | 0 |
| `min_capacitance` 违例网络数 | 29 | 0 | −29 |
| setup 违例路径数／TNS | 0／0 | 0／0 | 不变 |
| hold 违例路径数／TNS | 0／0 | 0／0 | 不变 |
| 总单元数（含层次） | 283476 | 285513 | +2037 |
| 叶单元数 | 279121 | 279485 | +364 |
| 组合逻辑面积 | 363804.690882 µm² | 364056.220478 µm² | +251.529596 µm² |
| 非组合逻辑面积 | 282091.721080 µm² | 282159.710688 µm² | +67.989608 µm² |
| 宏／黑盒面积 | 392192.868164 µm² | 392192.868164 µm² | 0 |
| 总面积 | 1.038089280126 mm² | 1.038408799330 mm² | +0.000319519204 mm²（+0.030780%） |

基线目录保持原样：

```text
results/dc_full_encoder_smic40_150MHz/run_clkgate_20261110_150800
```

## 4. 十二层真实 SAIF 功耗复算

功耗运行目录：

```text
results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_drc_20261111_175906
```

使用与修复网表相同的共享 SRAM Liberty 边界模型，并设置 `high_fanout_net_threshold=0`，完整计入时钟网络。日志包含 `SAIF_READ_OK` 和 `FULL_CLOCK_SAIF_POWER_PASS`。

| 功耗项 | 基线 | 修复后 | 变化 |
|---|---:|---:|---:|
| Cell Internal Power | 55.5833 mW | 55.6030 mW | +0.0197 mW |
| Net Switching Power | 6.7566 mW | 5.6532 mW | −1.1034 mW |
| Total Dynamic Power | 62.3399 mW | 61.2562 mW | −1.0837 mW |
| Cell Leakage Power | 94.7232 µW | 94.6735 µW | −0.0497 µW |
| 总功耗 | 62.4336 mW | 61.3499 mW | −1.0837 mW（−1.735764%） |
| 十二层能耗 | 289.716877 µJ | 284.688076 µJ | −5.028801 µJ |

### 4.1 SAIF 标注覆盖率

| 对象 | 基线用户标注率 | 修复后用户标注率 |
|---|---:|---:|
| Nets | 22.75%（67490） | 22.72%（67482） |
| Ports | 100.00%（5869） | 100.00%（5869） |
| Pins | 28.29%（301981） | 28.10%（300127） |

增量综合改变了部分单元和网络名称，因此修复后其余对象仍由 DC 的传播活动率或默认活动率补齐。修复后报告有 8 条活动率信息冲突提示，基线为 9 条。由于并非所有映射后对象都能直接对应 RTL SAIF，本次结果是与原流程一致的活动率驱动 pre-layout 估算，不应解释为门级 SAIF 完全标注或 post-layout 精确功耗。

### 4.2 功耗边界

- 不计 E203、任务序列器和 512 KiB 共享 SRAM 本体的面积／功耗。
- 计入共享 SRAM 的上述边界输入电容。
- 计入 AI Engine 时钟网络。
- 计入 132 个 RAMSP128X16 和 8 个 RAMTP128X16。
- 工艺与环境：SMIC40 HVT、TT／1.10 V／25 ℃、150 MHz、pre-layout。

## 5. 功能验证边界

本次没有修改 RTL，因此既有十二层 RTL 仿真的 `KWT1_12LAYER_RTL_PASS` 仍适用于原 RTL 设计。本次没有重新执行映射后门级功能仿真，不能据此声称新映射网表已经通过门级功能验证。

`final_constraints.rpt` 中仍会看到 `max_leakage_power` 的 `(VIOLATED)`：原因是未设置泄漏功耗预算，DC 将 Required 显示为 0。它不是 `max_transition`／`max_capacitance`／`min_capacitance` 设计规则违例，也不是 setup／hold 时序违例，未纳入本次 DRC 清零目标。

## 6. 关键原始证据

最终 DRC／时序／面积报告：

```text
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906/reports/final_constraints_6digits.rpt
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906/reports/timing_max_6digits.rpt
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906/reports/timing_min_6digits.rpt
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906/reports/qor.rpt
results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_20261111_175906/reports/area.rpt
```

功耗与标注报告：

```text
results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_drc_20261111_175906/reports/power_complete_groups_saif.rpt
results/dc_full_encoder_smic40_150MHz/saif_kwt1_12layer_clkgate_drc_20261111_175906/reports/saif_annotation_hier.rpt
```

复现脚本与边界模型：

```text
syn/dc/run_full_encoder_drc_repair.sh
syn/dc/scripts/repair_full_encoder_drc.tcl
syn/dc/scripts/report_full_encoder_saif_complete_clock.tcl
syn/dc/lib/shared_sram_512kbyte_boundary_tt_1p10v_25c.lib
syn/dc/scripts/compile_shared_sram_boundary_lib.tcl
```

最终网表由两轮增量修复得到：中间轮次为 `run_clkgate_drc_20261111_174505`，最终轮次以其 DDC／SDC 为输入。运行脚本支持通过 `BASE_RUN` 或 `BASE_DDC`／`BASE_SDC` 指定输入，不应把最终轮次误描述为从原始基线单次编译直接得到。
