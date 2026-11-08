# KWT-1 单层 Encoder RTL 验收报告

## 1. 验收范围与结论

本次使用真实 KWT-1 第 0 层权重和真实 `sample00_down` 输入，在 WSL Verilator 中完成单层 Encoder 的逐周期 RTL 回归。当前实测数据流为：

```text
X
 → Q/K/V → QKᵀ → ACC65/Q8.8 → FX16 Softmax → P(MXFP8) → PV
 → A(MXFP8) → AWc → ACC65/Q8.8 → +bc+X → LN1 → X1(Q8.8＋MXFP8)
 → FFN1(X1×W1) → ACC65/Q8.8 → 共享 SRAM 双组 spill
 → DMA 回读 → 共享 S Vector → +b1(Q8.8)
 → GELU RTL（LUT512/Q20，8 lane，II=1）→ G(signed-MXFP8)
 → FFN2(G×W2，K=256) → ACC65/Q8.8
 → +b2+X1 → LN2 → Y2(Q8.8＋MXFP8 Entry)
```

本轮完成了 FFN1 原始 ACC65 FIFO 的删除及共享 SRAM 中转改造，并完成两项时序优化：

1. spill 读请求只需领先一个已写 tile，不再等待整组 64 个 tile 全部写完；
2. b1 基址不变时跨 11 个 FFN1 任务复用本地 512 B 数据，不再重复读取。

最终结论：

- **完整单层核心实测 17,419 cycles，150 MHz 下为 116.126667 µs。**
- **包含初始 X／Wq 并行装载为 18,078 cycles，即 120.520000 µs。**
- 原 **32 项、34,944 bit 原始 ACC65 FIFO 及其宽读取 MUX 已删除**。
- 新中转存储为共享 SRAM 中 **4 KiB 双组 spill**，不新增私有 4 KiB SRAM 宏。
- 新 response FIFO 为 **8×308 bit＝2,464 bit**；转换误差与有效位侧带为 **4,616 bit**。
- 完整 Encoder 的独立整数 Golden 全部已比较项目均为 **0 失配**。
- 独立 FFN 数值核心满速与随机反压回归均为 **0 失配**。
- AB0／AB1／WB0／WB1 同 Bank 同拍读写冲突均为 **0**。
- 共享 SRAM 峰值读、写带宽均保持 **32 B/cycle**。
- 完整顶层 DC 已通过：Total cell area 为 **2.099332051948 mm²**，其中标准单元 **1.314946315620 mm²**、已计价 SRAM 宏 **0.784385736328 mm²**。

本结果是单层、单样本、行为级逐周期 RTL 验收，不是 12 层端到端回归，也不是物理实现 signoff。

## 2. FFN1 共享 SRAM 中转架构

### 2.1 ACC65 写边界转换

FFN1 MXE 每个 tile 输出 16 个 ACC65 数据。写共享 SRAM 前，16 个 `acc65_to_q88` 将其转换为 16 个有符号 Q8.8，组成一条 256 bit／32 B SRAM 写数据。

```text
MXE ACC65 tile
  → 16×ACC65/Q8.8
  → 32 B shared-SRAM write
  → DMA 32 B read response
  → 8 项 response FIFO
  → 共享 S Vector／bias＋GELU 数值核心
```

数值核心使用 `acc_q88_mode=1`，直接将 response 的 256 bit 解释为 16 个 Q8.8，不重复执行 ACC65 转换。转换误差标志随侧带保存，并注入原数值核心错误通路。

### 2.2 双组 spill 地址与容量

| 项目 | 参数 |
| --- | --- |
| spill 基址 | `0x7E400` |
| 地址范围 | `0x7E400..0x7F400`，结束地址不包含在内 |
| slot 数量 | 2，按四行组奇偶交替 |
| 每 slot 容量 | 64 tiles×32 B＝2 KiB |
| 总容量 | 4 KiB |
| slot 地址偏移 | slot 0：`+0x000`；slot 1：`+0x800` |
| tile 地址 | `spill_base + slot×0x800 + col_tile×32` |

最多允许两个连续四行组在飞。release 只有在该组 64 个 response 均被数值核心接受后才发生，因此新任务不会覆盖仍待读取的 slot。

### 2.3 流水化读写与 read-first 约束

首版要求 `group_write_count==64` 才开始 DMA 回读，引入了每组约 64 cycles 的额外等待。当前条件改为：

```text
group_write_count[current_slot] > read_req_count
```

因此第 N 个读请求只能在第 N 个 tile 已被 SRAM 写口接受之后发出。写计数为寄存器状态，同拍写入只在下一拍反映到读允许条件，满足当前共享 SRAM 的 read-first 语义；读请求不会越过已写数据。

### 2.4 b1 跨任务复用

首次任务或 `cfg_bias_base` 改变时，通过 16 次 32 B 读加载完整 b1，共 512 B。后续任务若基址不变，则保持 `bias_loaded` 和 `bias_mem`，不重新发起 b1 读取。

该优化消除了首版其余 10 个任务的重复 b1 读取，共减少 **10×512＝5,120 B** 核心读流量。最终相对原 `resource_merge` 基线不再增加额外的 b1 流量。

### 2.5 共享算子所有权

- 唯一 S Vector 实例由 `attention_softmax_s4_datapath` 持有，Softmax／LN／GELU 分时复用。
- 唯一 LN／GELU signed 双 Block Buffer 与 Entry Packer 由 `ln_q88_n5_shared_top` 持有。
- FFN spill 写与 N6 写回在 aux 写客户端 1 前按 `ffn1_busy` 互斥复用。
- FFN spill 读使用 tag `0x10`，b1 读使用 tag `0x00`，响应按 bit 4 分类。
- 完整 Encoder 不例化 GELU 私有 S Vector、双 Block Buffer 或 Entry Packer；独立 FFN 包装仅用于隔离回归。

## 3. 实测周期与性能对比

核心计时从 `core_start_cycle=4573` 到 `full_done_cycle=21992`，包含核心流程中的后续 Buffer 权重装载、spill 往返、量化、残差和 LN 排空，不包含启动前权重预加载及初始 X／Wq 装载。

| 阶段 | 实测 cycles | 150 MHz 时间 | 占核心总周期 |
| --- | ---: | ---: | ---: |
| Attention＋AWc＋残差 1＋LN1 | 7,993 | 53.286667 µs | 45.89% |
| FFN1＋spill＋Q8.8 bias＋GELU RTL＋G 量化 | 6,037 | 40.246667 µs | 34.66% |
| FFN2＋残差 2＋LN2 | 3,389 | 22.593333 µs | 19.46% |
| **完整单层核心** | **17,419** | **116.126667 µs** | **100%** |

关键时间戳：

| 事件 | 仿真 cycle |
| --- | ---: |
| 初始 X／Wq 并行装载开始 | 3,914 |
| 核心开始 | 4,573 |
| LN1 完成 | 12,566 |
| FFN1＋G 量化完成／FFN2 阶段开始 | 18,603 |
| LN2 与全层完成 | 21,992 |

| 计时口径 | cycles | 150 MHz 时间 |
| --- | ---: | ---: |
| 初始 X／Wq 并行装载 | 659 | 4.393333 µs |
| 完整单层核心 | 17,419 | 116.126667 µs |
| **含初始 X／Wq 装载的完整单层** | **18,078** | **120.520000 µs** |

初始 Wq 装载为 259 cycles，X 装载为 659 cycles，二者并行，因此额外关键路径为 659 cycles。

### 3.1 FFN1 阶段分解

| 组成 | 首版共享 SRAM spill | 当前优化后 | 变化 |
| --- | ---: | ---: | ---: |
| W1 装入 WB0 | 1,027 | 1,027 | 0 |
| 低半段 c0 | 1,555 | 1,555 | 0 |
| 低半段 c1 | 1,294 | 1,151 | **−143** |
| 高半段 9 组 | 9×321＝2,889 | 9×256＝2,304 | **−585** |
| **FFN1 阶段合计** | **6,765** | **6,037** | **−728** |

高半段恢复为每组 256 cycles，同时仍保持 AB0 单口 SRAM 先读后写约束，未引入同 Bank 读写冲突。

### 3.2 与此前基线比较

| 项目 | 原资源共享基线 | 首版 spill | 当前 spill | 当前相对原基线 |
| --- | ---: | ---: | ---: | ---: |
| Attention＋LN1 | 7,993 | 7,993 | 7,993 | 0 |
| FFN1＋GELU＋量化 | 5,646 | 6,765 | 6,037 | **＋391** |
| FFN2＋LN2 | 3,389 | 3,389 | 3,389 | 0 |
| 完整单层核心 | 17,028 | 18,147 | **17,419** | **＋391（2.30%）** |
| 含初始 X／Wq 装载 | 17,687 | 18,806 | **18,078** | **＋391（2.21%）** |

当前 391-cycle 增量是删除原始 ACC65 FIFO、改用共享 SRAM 中转后的实测性能代价。相对首版，流水化 spill 读写和 b1 复用共减少 **728 cycles**。

相对更早的软件 GELU 基线，当前核心由 19,581 降为 17,419 cycles，减少 **2,162 cycles（约 11.04%）**；含初始装载由 20,240 降为 18,078 cycles。

## 4. 独立逐位数值验收

校验脚本：`vxe_design/tools/verify_full_encoder_results.py`。  
机器可读结果：`vxe_design/results/q88_sram_spill/encoder_full/independent_numeric_check.json`。

当前环境使用纯 Python 执行与 Numba 版本相同的参考函数，只取消 JIT，不改变整数运算、查表或舍入规则。最终独立校验状态为 **PASS**。

| 校验项 | 检查数量 | 失配 |
| --- | ---: | ---: |
| LN1 前 AWc ACC65／Q8.8／残差 | 各 6,336 个有效元素 | **0／0／0** |
| LN1 Y Q8.8 | 6,336 个有效元素 | **0** |
| LN1 Entry data／scale | 50 Entries | **0／0** |
| FFN1 ACC65 RTL trace | 1,600 tiles，覆盖 25 个四行组 | **0** |
| GELU Q8.8 RTL trace | 3,200 个向量，25,344 个有效元素 | **0** |
| G MXFP8 codes／scales | 25,344 codes／792 scales | **0／0** |
| FFN2 ACC65／Q8.8／残差 | 各 6,336 个有效元素 | **0／0／0** |
| LN2 Y Q8.8 | 6,336 个有效元素 | **0** |
| LN2 Entry data／scale | 50 Entries | **0／0** |
| 转换错误／LN 错误 | 全层 | **0／0** |

`summary.json` 中的 `RTL_COMPLETE_PASS_PENDING_GOLDEN` 是 RTL 仿真落盘时、外部 Golden 尚未执行的中间状态；最终数值结论以 `independent_numeric_check.json` 的 **PASS** 为准。

独立 FFN 数值核心也完成满速和随机反压回归：

| 套件 | cycles | 反压统计 | 数值结果 |
| --- | ---: | --- | --- |
| 满速 | 3,427 | fill stalls＝0，input bubbles＝0 | 0 失配 |
| 随机反压 | 3,584 | fill stalls＝157，input bubbles＝427 | 0 失配 |

两套均检查 1,600 个 FFN1 tile、3,200 个 GELU 向量和 200 个 Entry。独立套件验证通用数值核心；共享 SRAM spill 调度与完整顶层仲裁由完整 Encoder 回归覆盖。

## 5. 协议、Buffer 与共享 SRAM 流量

### 5.1 LN 协议计数

| 项目 | LN1 | LN2 | 合计 |
| --- | ---: | ---: | ---: |
| ACC tile | 400 | 400 | 800 |
| residual beat | 800 | 800 | 1,600 |
| Y beat | 800 | 800 | 1,600 |
| MXFP8 Entry | 50 | 50 | 100 |
| Y SRAM 写次数 | 400 | 400 | 800 |
| Entry SRAM 写次数 | 0 | 50 | 50 |

### 5.2 复用 Buffer 实测流量

核心窗口内每次 Entry 读写均为 132 B：

| Bank | 读 Entry | 读字节 | 写 Entry | 写字节 | 同 Bank 同拍读写冲突 |
| --- | ---: | ---: | ---: | ---: | ---: |
| AB0 | 8,352 | 1,102,464 B | 222 | 29,304 B | **0** |
| AB1 | 4,098 | 540,936 B | 228 | 30,096 B | **0** |
| WB0 | 7,200 | 950,400 B | 256 | 33,792 B | **0** |
| WB1 | 5,250 | 693,000 B | 210 | 27,720 B | **0** |

### 5.3 共享 SRAM 流量与峰值

| 项目 | 核心窗口 | 含初始 X／Wq 装载 |
| --- | ---: | ---: |
| 读流量 | 234,272 B | 245,096 B |
| 普通 DMA 写流量 | 192,200 B | 192,200 B |
| 初始化写流量 | 160 B | 160 B |
| 统一写口总流量 | 192,360 B | 192,360 B |
| 峰值读带宽 | **32 B/cycle** | **32 B/cycle** |
| 峰值总写带宽 | **32 B/cycle** | **32 B/cycle** |
| 实际读带宽取值 | 0／1／32 B/cycle | 0／1／32 B/cycle |
| 实际总写带宽取值 | 0／4／32 B/cycle | 0／4／32 B/cycle |

FFN1 spill 共 1,600 tiles，因此新增流量为：

- spill 写：1,600×32 B＝**51,200 B**；
- spill 读：1,600×32 B＝**51,200 B**。

相对原 `resource_merge` 核心读流量 183,072 B、写流量 141,160 B，当前恰好各增加 51,200 B。b1 复用后没有额外重复 b1 流量。统一写口已经包含初始化写，普通写与初始化写只是总写入的分项，不能再次相加为 64 B/cycle。

## 6. 存储资源变化与 DC 实测

| 资源 | 原实现 | 当前实现 |
| --- | --- | --- |
| 原始 ACC65 FIFO | 32 项，合计 34,944 bit，含原元数据 | **已删除** |
| 原始 ACC65 宽读取 MUX | 32 项宽数据选择 | **已删除** |
| Q8.8 response FIFO | 无 | 8×308 bit＝2,464 bit |
| 转换误差／有效位侧带 | FIFO 内随原始 ACC 保存 | 4,616 bit |
| spill 数据区 | 无 | 共享 SRAM 地址空间 4 KiB |
| b1 本地存储 | 16×256 bit | 保持 16×256 bit，增加跨任务复用控制 |

新 response FIFO 与侧带合计 **7,080 bit**，相对原 34,944 bit FIFO 少 **27,864 bit**，另有少量计数器和地址控制变化。4 KiB spill 是既有共享 SRAM 的地址分配，不等于新增 4 KiB 私有存储宏。

当前完整顶层已在 SMIC40 HVT、TT／1.10 V／25 ℃、6.667 ns 条件下完成 DC，批次为 `run_20261108_214022`，状态为 `passed`：

| 面积项 | 当前完整 Encoder |
| --- | ---: |
| 组合逻辑 | 0.776210136670 mm² |
| 非组合逻辑 | 0.538736178950 mm² |
| **标准单元合计** | **1.314946315620 mm²** |
| 已计价 SRAM 宏 | **0.784385736328 mm²** |
| **Total cell area** | **2.099332051948 mm²** |

宏数量保持 264 个 `RAMSP128X16`＋16 个 `RAMTP128X16`，FFN1 spill 私有 SRAM 宏为 0。512 KiB 共享 SRAM 仍按零面积黑盒排除，E203 未例化，因此上述数值不是完整 SoC 或最终 die 面积。

相对 N6 基线 `1.926260534407 mm²`，当前总面积增加 **0.173071517541 mm²（8.984845%）**；标准单元面积增加 **15.156786%**，宏面积不变。**N6 基线不包含当前新增的完整 FFN／GELU 数据通路，所以该差值不是 spill 改造前后的隔离对比，也不能当作删除 ACC65 FIFO 的净面积收益。** 若需量化 FIFO 改造的独立收益，仍需对 spill 前的同完整范围版本运行对照 DC。

完整面积分解与复现路径见 `attention_top/DC_AI_Engine_当前顶层面积报告.md`。

## 7. 更新后的完整泳道图

![KWT-1 完整单层 Encoder RTL 泳道图](q88_sram_spill/encoder_full/full_encoder_swimlane.png)

泳道图使用 `q88_sram_spill/encoder_full/timeline.json` 的真实任务窗口，覆盖初始 X／Wq 装载至 LN2 完成的 **18,078-cycle** 口径。图中包括：

- Attention、AWc、两次残差与 LN、FFN1／FFN2 四行组任务；
- FFN1 Q8.8 spill 写与 DMA 回读、真实 GELU RTL、bias、量化和 G 写回；
- AB0／AB1／WB0／WB1 的读写数据名与分组窗口；
- DMA 从共享 SRAM 读取的权重、偏置、残差和 LN 参数；
- 共享 SRAM 逐周期读／写字节曲线及 Bank 冲突标记。

任务色块表示首次至末次活动窗口，包含等待和反压，不代表模块持续满负荷；非连续读写以内部竖条纹表示。

覆盖检查结果：

- 核心窗口：8,685 次共享 SRAM 读授权、234,272 B，遗漏 0、重复或无效覆盖 0。
- 含初始装载窗口：9,341 次读授权、245,096 B，遗漏 0、重复或无效覆盖 0。
- 两种口径下 AB0／AB1／WB0／WB1 的全部读写标注遗漏均为 0。

原始数据与脚本：

- `q88_sram_spill/encoder_full/summary.json`：周期和数值核心统计。
- `q88_sram_spill/encoder_full/traffic.csv`：逐周期流量与地址。
- `q88_sram_spill/encoder_full/traffic_summary.json`：核心窗口汇总。
- `q88_sram_spill/encoder_full/traffic_summary_with_init.json`：含初始装载汇总。
- `q88_sram_spill/encoder_full/sram_read_annotation_coverage.json`：SRAM 读标注覆盖检查。
- `q88_sram_spill/encoder_full/buffer_annotation_coverage.json`：Buffer 标注覆盖检查。
- `vxe_design/tools/plot_full_encoder_swimlane.py`：绘图脚本，可用 `FULL_RESULT_DIR` 选择结果目录。

## 8. 当前共享 SRAM 映射

```text
原始 X Q8.8         0x61000..0x64200
X1 Y Q8.8           0x64200..0x67400
LN2 Y Q8.8          0x67400..0x6A600
W1/W2 交错源区       0x6C000..0x7C000
  W1                codes +0，scale +64，基址 0x6C000
  W2                codes +32，scale +96，基址 0x6C020
b1 Q8.8             0x7C000 起，256×16 bit＝512 B
LN2 Entry           0x7C400..0x7E340
FFN1 Q8.8 spill     0x7E400..0x7F400，双 slot，共 4 KiB
```

W1／W2 在启动前已经预加载到共享 SRAM，核心阶段只执行共享 SRAM 到 WB 的装载，不发生运行时 Host 重装。

## 9. 本轮回归结果

| 回归 | 结果 | 周期／规模 | 数值与协议 |
| --- | --- | --- | --- |
| 完整 Encoder＋独立 Golden | PASS | 17,419 cycles | 全部已比较项目 0 失配 |
| 独立 FFN 满速 | PASS | 3,427 cycles | 1,600 tiles、3,200 GELU、200 Entries，0 失配 |
| 独立 FFN 随机反压 | PASS | 3,584 cycles | 同上，0 失配 |
| AB／WB 同 Bank 冲突检查 | PASS | 全层逐周期 | 冲突 0 |
| SRAM 读写带宽检查 | PASS | 全层逐周期 | 峰值读／写均 32 B/cycle |
| SRAM 读标注覆盖 | PASS | 核心及含初始装载两种口径 | 遗漏 0、重复或无效覆盖 0 |
| AB／WB 标注覆盖 | PASS | 核心及含初始装载两种口径 | 遗漏 0 |

结果目录：`vxe_design/results/q88_sram_spill/encoder_full/`。  
独立 FFN 日志：`vxe_design/results/q88_sram_spill/ffn_standalone_run.log`。

## 10. 验收边界与后续工作

- 当前仅验证第 0 层、单个真实输入；仍需多样本回归和全网精度复扫。
- 仍需实现 12 层权重地址、层状态和 Buffer 所有权调度，以及 Patch Projection、位置编码、class token 和分类头。
- 17,419／18,078 cycles 是行为级逐周期 RTL 结果；本次 pre-layout DC 的 150 MHz setup 已收敛，但仍有 8 条 hold、13 条 max-transition 和 min-capacitance 显示精度余项，不能宣称完整时序／DRC signoff。
- 当前 FFN1 spill 相对原 FIFO 基线增加 391 cycles，后续若需继续优化，应优先分析低半段 c0 的 1,555-cycle 窗口，而不是恢复已删除的原始 ACC65 FIFO。
- 当前 DC 与 N6 的面积差包含新增 FFN／GELU，不能作为 FIFO 净收益；若需隔离该收益，仍需对 spill 前的同完整范围版本运行对照 DC。
- 后续仍需布局布线、寄生参数提取和物理时序复核，才能确认最终 PPA 与 signoff 状态。
