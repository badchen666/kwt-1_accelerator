# 当前单层 Attention 参数与优化方向

## 1. 当前版本与评价边界

当前版本：**单套 4 路倒数＋128 项 S Vector FIFO＋128 项 Exp FIFO＋Packer 无概率 Block／Entry 工作副本**。

本文参数和性能均对应 `sim/results/sfifo128_attention_results.json`。核心周期不包含测试平台的 SRAM 预装、初始 X／Wq Buffer 填充和最终验证读回；包含 Q 阶段开始到 PV_hi 写回完成的调度、计算、量化、等待和阶段排空。

这里的“单层 Attention”不包括输出投影、残差、LayerNorm 和 FFN。

## 2. 模型与矩阵参数

| 参数 | 当前值 |
| --- | ---: |
| Token 数 T | 99 |
| 特征维 D | 64 |
| Attention 头数 | 1 |
| QK 缩放 | 1／sqrt(64)＝1／8 |
| MXFP8 Block 归约长度 | 32 |
| MXE 行／列 tile | 4×4 |
| Softmax 行组 | 4 行／组，共 25 组，最后 1 组 3 个有效行 |
| P 分块 | P_lo＝64 行，P_hi＝35 行 |

| GEMM | M×N×K | MXE 发射周期 | 当前额外排空 |
| --- | --- | ---: | ---: |
| Q＝XWq | 99×64×64 | 800 | 8 |
| K＝XWk | 99×64×64 | 800 | 8 |
| V＝XWv | 99×64×64 | 800 | 8 |
| QKᵀ | 99×99×64 | 1250 | 58 |
| PV_lo | 64×64×99 | 1024 | 8 |
| PV_hi | 35×64×99 | 576 | 8 |
| **合计** | — | **5250** | — |

发射周期计算公式为：

```text
ceil(M/4) × ceil(N/4) × ceil(K/32)
```

## 3. 硬件与接口参数

| 模块 | 当前参数 |
| --- | --- |
| MXE | 4 个 MXE×4 lane＝16 lane；理论峰值 512 MAC/cycle |
| 共享 SRAM | 512 KiB，4 Bank×128 KiB；行为级 1R1W／Bank |
| 共享 SRAM 带宽 | 两路 16 B 读＋两路 16 B 写，合计 32 B/cycle 读＋32 B/cycle 写 |
| 共享 SRAM 冲突 | 同方向两通道访问同一 Bank 时通道 1 被反压；读写端口独立 |
| Weight Buffer | 2 Bank×128 Entry；每 Entry 132 B；总数据容量 33792 B |
| Activation Buffer | 2 Bank×128 Entry；每 Entry 132 B；总数据容量 33792 B |
| 复用 Buffer 限制 | 同一 Bank 单端口，不能同拍读写；写非活跃 Bank |
| Buffer Entry | 4×32 E4M3＝1024 bit data＋4×8 bit scale＝1056 bit＝132 B |
| 通用量化器 | FP32→MXFP8；32 元素／Block；最大 2 outstanding |
| DMA | 32 B 数据拍；描述符控制；NICE doorbell；Generic／Weight／Activation／Quant 通路 |
| 当前控制 | C++ 逐周期测试平台驱动 NICE；当前顶层未例化 E203 |
| 目标时钟 | 150 MHz，6.667 ns |

## 4. 数据格式与量化参数

| 数据 | 格式与规则 |
| --- | --- |
| X／Wq／Wk／Wv | 测试平台离线量化为 MXFP8 E4M3＋E8M0，不经过内部通用量化器 |
| MXE 普通输出 | ACC65 经原 FP32 Packer 输出 FP32 |
| MXE 内部累加 | signed 65 bit，数值为 `acc×2^-32` |
| QK／8 | signed Q8.8，16 bit；直接计算 `RNE(acc×2^-27)` |
| QK 范围 | −128～127.99609375；范围错误和正向舍入饱和按冻结合同处理 |
| exp | unsigned Q1.15；`exp(0)=0x8000`；257 项 LUT 表点／256 区间 |
| 行和 | unsigned 22 bit 精确整数累加，最大 `99×32768` |
| 倒数 | `RNE(2^53/行和)`，最多 39 bit；单套 4 路单元 |
| 归一化概率 | unsigned Q1.15；`RNE(exp×reciprocal/2^38)` |
| P 编码 | Softmax 本地 E8M0 scale＋E4M3 RNE，32 元素／Block |
| P 数量 | 396 个有效 Block，含第 100 行 padding 后共 400 Block／100 Entry |
| PV 输出 | FP32 写回共享 SRAM，最终 DMA 逐位读回 |

### 通用量化 Block 数量

| 矩阵 | 有效 Block | 含 padding 的硬件 Block | 下一运算角色 |
| --- | ---: | ---: | --- |
| Q | 198 | 200 | QK 的 Activation |
| K | 198 | 200 | QK 的 Weight，按 Kᵀ 装载 |
| V | 256 | 256 | PV 的 Weight，沿 token 维量化 |
| **合计** | **652** | **656** | — |

P 不再经过这套通用量化器，因此旧 R9 的 P 量化流量已经删除。

## 5. Softmax 存储与面积参数

### 5.1 主要存储资源

| 存储单元 | 当前组织 | 数据／元数据容量 | 实现方式 |
| --- | --- | ---: | --- |
| S Vector FIFO | 128 项，每项 128 bit data＋20 bit metadata | 2048 B＋320 B＝2368 B | 8 个 RAMTP128X16＋metadata／控制 |
| Exp FIFO | 128 项，每项 128 bit data＋20 bit metadata | 2048 B＋320 B＝2368 B | 8 个 RAMTP128X16＋metadata／控制 |
| 概率双 Buffer | 2×2048 bit | 512 B | 当前为标准单元寄存器 |
| Entry Packer | 1×1024 bit Entry 数据＋scale／控制 | ≥128 B＋控制 | 已删除独立 `work_data` 副本 |
| P 系统存储 | 100 Entry 直写 AB0 | 13200 B，复用已有 AB0 | 不增加独立 P SRAM |

S FIFO 每个完整四行组需要 50 项，128 项允许两组完整预留＋28 项，不再能同时预留三组 50 项。当前实测增加的等待没有延长最终单层关键路径。

### 5.2 当前 Softmax 独立 DC

工艺口径：SMIC40 HVT、TT 1.10 V／25 ℃、150 MHz、`compile_ultra -no_autoungroup`。

| 面积项 | 当前结果 |
| --- | ---: |
| 组合逻辑 | 121710.960441 μm² |
| 非组合逻辑 | 93231.936575 μm² |
| 16 个 SRAM 宏 | 77644.265625 μm² |
| 标准单元小计 | 214942.897016 μm² |
| **总单元面积** | **292587.162641 μm²＝0.292587 mm²** |
| S Vector FIFO 层次面积 | 71525.1305 μm² |

相对单倒数＋150 项 S FIFO，面积减少 0.042716 mm²（12.74%）；相对最初双倒数＋150 项版本累计减少 16.75%。这是 pre-layout cell area，不包含布线、拥塞和宏间距。

150 MHz 主时钟 WNS／TNS 为 0，但仍有一个约 0.01 ns 的 max-transition 违例和 SRAM `create_generated_clock` UID-259 约束问题，不能作为完整时序签核结果。

## 6. 当前性能与带宽

### 6.1 总体指标

| 指标 | 当前值 |
| --- | ---: |
| 核心周期 | **6758 cycles** |
| 核心时间 | **45.05333333 μs @150 MHz** |
| MXE 发射周期 | 5250 cycles |
| 非发射周期 | 1508 cycles |
| MXE 发射率 | **77.68570583%** |
| 共享 SRAM 读授权周期／利用率 | 3141／46.478248% |
| 共享 SRAM 写授权周期／利用率 | 3405／50.384729% |
| 有效读／写字节 | 92576／108960 B |
| 平均有效读／写带宽 | 13.698727／16.123113 B/cycle |
| Softmax 最大 Group II | 55 cycles |
| QK credit stall | 51 cycles |
| P_lo 就绪／QK 结束 | 6396／6646 cycles |
| P_hi 就绪／PV_lo 结束 | 6891／7930 cycles |
| P 共享 SRAM 流量 | 0 B |

与 R9 的 8032 cycles 相比减少 1274 cycles；与双倒数＋150 项 S FIFO 的 6638 cycles 相比增加 120 cycles，这是用性能换面积的当前选择。

### 6.2 阶段分解

| 阶段 | 阶段周期 | MXE 发射周期 | 主要并行工作／等待原因 |
| --- | ---: | ---: | --- |
| Q | 844 | 800 | Wk 预取；Q FP32 写回 |
| K | 1363 | 800 | Q 量化、Wv 预取；阶段末等待量化完成 |
| V | 1300 | 800 | K 量化；阶段末等待 K 量化和 V 写回 |
| QKᵀ | 1555 | 1250 | Softmax、V 量化；等待 P_hi 和 V 量化收尾 |
| PV_lo | 1076 | 1024 | P_hi 已就绪；O_lo FP32 写回 |
| PV_hi | 620 | 576 | O_hi FP32 写回 |
| **合计** | **6758** | **5250** | — |

当前最大的优化空间在 K、V 和 QK 阶段，而不是继续增加 MXE 数量。

## 7. 优化方向与优先级

### P0：优化单倒数调度，先恢复 Softmax 余量

当前单套 4 路倒数使最大 Group II 从 50 增至 55，并产生 51 拍 QK credit stall。虽然 128 项 S FIFO 的最终周期没有继续增加，但单倒数相对双倒数仍带来 120 拍总周期回退。

建议：

- 缩短倒数开始前的描述符等待和上下文交接；
- 让下一组倒数与当前组归一化尽可能重叠；
- 检查完成拍旁路、active／context 释放和 FIFO 反压是否有多余空拍；
- 优先把 Group II 从 55 降回接近 50，再决定是否增加硬件。

直接恢复第二套 4 路倒数是可选对照方案，历史结果约为 6638 拍，但会增加面积，不应在未做调度优化前直接回退当前面积决策。

### P1：去除 K／V 阶段的粗粒度完成屏障

K 阶段为 1363 拍、V 阶段为 1300 拍，均明显高于 800 拍 MXE 发射。

建议将启动条件从“上一矩阵量化／写回全部完成”改为真实依赖：

- V 启动只等待 Wv Bank、X Bank、输出写回通路及必要的 K Bank 释放；
- QK 启动只等待 Q／K 量化装载完成和对应 Bank 可读，不额外等待无关 V 写回；
- 允许多个量化／写回任务预排队，但保留逐行／逐列数据就绪检查；
- 为 MXE 增加 `WAIT_QUANT`、`WAIT_WRITER`、`WAIT_BANK`、`WAIT_SRAM` 等原因计数，防止只移动等待位置。

这是当前最优先的系统性能方向之一。

### P2：提高 Q／K／V 通用量化有效吞吐

理论上一个 128 B FP32 Block 在 32 B/cycle 读带宽下需要 4 拍。当前实测：

| 任务 | 含 padding Block | 量化区间 | 平均周期／Block |
| --- | ---: | ---: | ---: |
| Q | 200 | 1358 | 6.79 |
| K | 200 | 1106 | 5.53 |
| V | 256 | 1414 | 5.52 |

建议：

- 对即将阻塞 MXE 的量化读取动态提高优先级，其他请求空闲时保持 work-conserving；
- 调整 FP32 地址交织，减少量化读取与权重预取、Generic 写回相关访问的同 Bank 冲突；
- 提前准备描述符、目标 Entry 和 Packer 配置，消除任务间空窗；
- 分别统计数据未就绪、SRAM 未授权、量化器内部和 Bank 不可写 stall。

双 outstanding 已足够隐藏当前部分读取延迟，继续单纯增加 outstanding 不是首选。增加第二量化器前必须解决 32 B/cycle 输入带宽，否则不能假定吞吐翻倍。

### P3：评估 P_hi 的 Bank 切换，缩短 QK 后等待

当前 100 个 P Entry 全部写 AB0。PV_lo 也读 AB0，因此在 Softmax 写 P_hi 尾部时不能提前读 P_lo，这是单端口 Bank 的真实结构限制，不是简单删除软件屏障就能解决。

可评估：

- QK 完成后 AB1 中的 Q 已释放，后续 P_hi 行组改写 AB1；
- 对 QK 完成前已经产生的 P_hi 行组，使用小规模暂存或保持 AB0，并设计跨 Bank 的 PV_hi 地址映射；
- 让 PV_lo 读 AB0 与 Softmax 尾行写 AB1 并行；
- 严格验证 Fill Arbiter 的活跃 Bank 保护、Entry 地址和 PV_hi 的 bank／offset 切换。

该方案需要额外控制或少量暂存，必须以总周期和面积共同验收，不能假设无代价提前启动 PV。

### P4：继续压缩 Softmax 存储，但不优先牺牲关键吞吐

- 概率双 Buffer 目前为 512 B 标准单元，是宏化或进一步复用的候选；需比较多端口宏、短宽宏和寄存器的实际面积。
- 128 项 S FIFO 已证明总周期不变，不建议在没有真实回归的情况下继续减深。
- Exp FIFO 当前为 128 项；继续减深必须代入真实 normalize stall 和单倒数服务率，而不是只看平均吞吐。
- Packer 已删除概率 Block 和 Entry 工作副本，后续重点应放在宽组合选择、布线和剩余寄存器，而不是重复删除已经不存在的副本。

### P5：为完整 Encoder 预留直接输出量化通路

当前 PV 输出仍写 FP32。接入输出投影、FFN 和 LayerNorm 后，应评估：

- ACC65→FP32→共享 SRAM→量化器的现有通路；
- ACC65→定点／MXFP8 的直接通路；
- bias、残差和 LayerNorm 对数值格式的要求；
- 直接通路节省的 SRAM 流量与新增转换逻辑的面积、时序。

不能直接把 QK 的 SQ8.8 格式无条件复用到所有 GEMM；每种输出都需要独立范围和全网精度验证。

### P6：完成统一 PPA 和完整系统验证

- 修复 Softmax SRAM 生成时钟约束及 output-select max-transition；
- 将当前 Softmax 与 DMA／MXE／Buffer 放入同一顶层重新 DC，不能简单相加旧报告后宣称顶层 PPA；
- 加入输出投影、LayerNorm、FFN 和 GELU 后重新评估带宽，旧单层 Attention 的带宽余量不一定足够；
- 最终用完整 Encoder、12 层调度和真实测试集验证性能与 Top-1。

## 8. 推荐执行顺序

```text
单倒数调度优化
  → K／V 真实依赖启动与等待原因计数
  → Q／K／V 量化供给和 Bank 排布
  → P_hi Bank 切换与 PV_lo 提前启动
  → 概率 Buffer 面积优化
  → 完整 Encoder 数据通路与统一 PPA
```

每一步都必须保存当前 P Entry、最终 O DMA 读回和数值误差作为检查点。性能优化允许周期 JSON 改变，但不允许数值、量化编码、Entry 内容或协议正确性无声变化。
