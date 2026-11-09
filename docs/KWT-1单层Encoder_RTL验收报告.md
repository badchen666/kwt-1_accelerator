# KWT-1 单层 Encoder RTL 验收报告

## 1. 验收范围与结论

本次使用真实 KWT-1 第 0 层权重和真实 `sample00_down` 输入，在 WSL Verilator 中完成单层 Encoder 的逐周期 RTL 回归。当前实测数据流为：

```text
X
 → Q/K/V → QKᵀ → ACC65/Q8.8 → FX16 Softmax → P(MXFP8) → PV
 → A(MXFP8) → AWc → ACC65/Q8.8 → +bc+X → LN1 → X1(Q8.8＋MXFP8)
 → FFN1(X1×W1) → ACC65/Q8.8
 → 共享 SRAM spill（低半双组；高半 18 KiB 线性区）
 → DMA 回读 → 共享 S Vector → +b1(Q8.8)
 → GELU RTL（LUT512/Q20，8 lane，II=1）→ G(signed-MXFP8)
 → G_hi 写入共享 SRAM → Activation DMA 回填 AB0
 → FFN2(G×W2，K=256；高半连续任务) → ACC65/Q8.8
 → +b2+X1 → LN2 → Y2(Q8.8＋MXFP8 Entry)
```

本轮在既有共享 SRAM 中转和 b1 复用基础上，完成高半段连续化：

1. FFN1_hi 由 9 个受双 slot 信用限制的任务合并为一个连续 35 行 MXE 任务，使用 9 个线性 spill group；
2. G_hi 的 72 个 MXFP8 Entry 串行写入共享 SRAM，再由 Activation DMA 一次回填 AB0 Entry 0～71；
3. FFN2_hi 合并为一个连续 35 行任务，不再按四行组拆分；
4. ACC spill 写保持高优先级，G Entry 写利用写口空隙，不增加私有大容量数据 SRAM。

最终结论：

- **完整单层核心实测 16,912 cycles，150 MHz 下为 112.746667 µs。**
- **包含初始 X／Wq 并行装载为 17,571 cycles，即 117.140000 µs。**
- 相对冻结基线 `b3aa490`，完整核心及含初始装载口径均减少 **507 cycles（3.380 µs）**。
- 原 **32 项、34,944 bit 原始 ACC65 FIFO 及其宽读取 MUX 保持删除**。
- 低半段使用共享 SRAM **4 KiB 双组 spill**；高半段使用 **18 KiB 线性 spill＋36 KiB G_hi 中转区**，均为既有共享 SRAM 地址分配。
- 完整 Encoder 的独立整数 Golden 全部已比较项目均为 **0 失配**。
- AB0／AB1／WB0／WB1 同 Bank 同拍读写冲突均为 **0**。
- 共享 SRAM 峰值读、写带宽均保持 **32 B/cycle**。
- 当前完整顶层 DC 实测面积为 **2.111763295624 mm²**，较连续化前增加 **0.012431243676 mm²（0.592152%）**；已计价 SRAM 宏面积保持 **0.784385736328 mm²** 不变。

第 1～10 节是单层、单样本、行为级逐周期 RTL 验收，不是物理实现 signoff；第 11 节另给出同一真实输入的 12 层逐层链接回归结果。

## 2. FFN1 共享 SRAM 中转与高半段连续化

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

数值核心使用 `acc_q88_mode=1`，直接将 response 的 256 bit 解释为 16 个 Q8.8，不重复执行 ACC65 转换。低半段转换误差与有效位继续随侧带保存；高半段在 ACC 写边界检查转换错误并注入统一错误通路。

### 2.2 spill 与 G_hi 地址分配

| 区域 | 地址范围（结束地址不包含） | 容量与组织 |
| --- | --- | --- |
| 低半段 Q8.8 spill | `0x7E400..0x7F400` | 2 slot×2 KiB＝4 KiB，按四行组奇偶交替 |
| 高半段 Q8.8 spill | `0x4D000..0x51800` | 9 group×2 KiB＝18 KiB，线性布局 |
| G_hi MXFP8 中转 | `0x55000..0x5E000` | 72 Entries×512 B 地址步长＝36 KiB |

低半段 tile 地址保持 `spill_base + slot×0x800 + col_tile×32`。高半段改为 `0x4D000 + local_group×0x800 + col_tile×32`，9 个四行组拥有互不覆盖的存储区，因此 MXE 发射不再受两个 slot 的信用上限约束。

G_hi 每个 Entry 由 4 个 lane 组成，每 lane 为 `code@+0／scale@+64`，lane 步长 128 B，Entry 步长 512 B。写回时每个 Entry 串行发送 4 条 32 B code 和 4 条 1 B scale；实际有效数据为 132 B，未写的地址间隔不计量为流量。新增串行缓冲为 **1,024 bit code＋32 bit scale**，另有一个 pending、Entry 索引、beat 和组尾控制。

### 2.3 流水化读写与连续任务约束

spill 读请求仍遵守以下 read-first 条件：

```text
group_write_count[current_group] > read_req_count
```

第 N 个读请求只能在第 N 个 tile 已被 SRAM 写口接受之后发出。写计数为寄存器状态，同拍写入只在下一拍反映到读允许条件，读请求不会越过已写数据。

高半段 `cfg_g_sram_mode=1` 时，MXE issue 不再检查两组信用，但下游 response、GELU 和量化反压仍然保留。ACC spill 写使用较高优先级；G Entry 写只在无 ACC 写且写口就绪时发射。`busy` 持续到最后一个 G scale beat 被接受。Entry Packer 的 `last` 按每 8 Entries 的四行组解释，不作为整个 72 Entry 高半任务的结束条件。

### 2.4 b1 跨任务复用

首次任务或 `cfg_bias_base` 改变时，通过 16 次 32 B 读加载完整 b1，共 512 B。后续任务若基址不变，则保持 `bias_loaded` 和 `bias_mem`，不重新发起 b1 读取。当前三个 FFN1 任务仍只读取一次 b1，没有新增重复偏置流量。

### 2.5 共享算子与 Buffer 所有权

- 唯一 S Vector 实例由 `attention_softmax_s4_datapath` 持有，Softmax／LN／GELU 分时复用。
- 唯一 LN／GELU signed 双 Block Buffer 与 Entry Packer 由 `ln_q88_n5_shared_top` 持有。
- FFN spill／G_hi 写与 N6 写回在 aux 写客户端 1 前按 `ffn1_busy` 互斥复用。
- FFN spill 读使用 tag `0x10`，b1 读使用 tag `0x00`，响应按 bit 4 分类。
- FFN1_hi 连续任务先读完 AB0 中的 X1，再将 G_hi 写入共享 SRAM；随后 Activation DMA 回填 AB0 Entry 0～71，FFN2_hi 连续读取这些 Entry。
- 完整 Encoder 不例化 GELU 私有 S Vector、双 Block Buffer 或 Entry Packer；独立 FFN 包装仅用于隔离回归。

## 3. 实测周期与性能对比

核心计时从 `core_start_cycle=4573` 到 `full_done_cycle=21485`，包含核心流程中的后续 Buffer 权重装载、spill 往返、G_hi 回载、量化、残差和 LN 排空，不包含启动前权重预加载及初始 X／Wq 装载。

| 阶段 | 实测 cycles | 150 MHz 时间 | 占核心总周期 |
| --- | ---: | ---: | ---: |
| Attention＋AWc＋残差 1＋LN1 | 7,993 | 53.286667 µs | 47.26% |
| FFN1＋spill＋Q8.8 bias＋GELU RTL＋G 量化／回载 | 5,610 | 37.400000 µs | 33.17% |
| FFN2＋残差 2＋LN2 | 3,309 | 22.060000 µs | 19.57% |
| **完整单层核心** | **16,912** | **112.746667 µs** | **100%** |

关键时间戳：

| 事件 | 仿真 cycle |
| --- | ---: |
| 初始 X／Wq 并行装载开始 | 3,914 |
| 核心开始 | 4,573 |
| LN1 完成 | 12,566 |
| FFN1_hi 连续流完成 | 17,597 |
| G_hi→AB0 回载完成／FFN2 阶段开始 | 18,176 |
| LN2 与全层完成 | 21,485 |

| 计时口径 | cycles | 150 MHz 时间 |
| --- | ---: | ---: |
| 初始 X／Wq 并行装载 | 659 | 4.393333 µs |
| 完整单层核心 | 16,912 | 112.746667 µs |
| **含初始 X／Wq 装载的完整单层** | **17,571** | **117.140000 µs** |

初始 Wq 装载为 259 cycles，X 装载为 659 cycles，二者并行，因此额外关键路径为 659 cycles。

### 3.1 FFN1 阶段分解

| 组成 | 当前实测 cycles |
| --- | ---: |
| W1 装入 WB0 | 1,027 |
| 低半段 c0 | 1,555 |
| 低半段 c1 | 1,151 |
| FFN1_hi 连续流（含 G_hi 写共享 SRAM） | 1,298 |
| G_hi→AB0 Activation DMA | 579 |
| **FFN1＋G 阶段合计** | **5,610** |

旧高半段为 9×256＝2,304 cycles；当前连续流与显式回载合计 1,298＋579＝**1,877 cycles**，减少 **427 cycles**。G_hi 回载是当前完全暴露在关键路径上的链尾开销，未在报告中算作已隐藏。

### 3.2 与冻结基线比较

| 项目 | `b3aa490` 基线 | 当前实测 | 变化 |
| --- | ---: | ---: | ---: |
| Attention＋LN1 | 7,993 | 7,993 | 0 |
| FFN1＋GELU＋量化／回载 | 6,037 | 5,610 | **−427** |
| FFN2＋LN2 | 3,389 | 3,309 | **−80** |
| 完整单层核心 | 17,419 | **16,912** | **−507（2.91%）** |
| 含初始 X／Wq 装载 | 18,078 | **17,571** | **−507（2.80%）** |
| 150 MHz 核心延迟 | 116.126667 µs | **112.746667 µs** | **−3.380000 µs** |

FFN1 的 427-cycle 收益来自高半段连续化；FFN2_hi 合并为连续任务另减少 80 cycles。当前核心也比更早的 17,028-cycle 资源共享基线少 116 cycles，但两者数据通路和流量不同，不能将该差值解释为单一改造的孤立收益。

## 4. 独立逐位数值验收

校验脚本：`tools/verify_full_encoder_results.py`。
机器可读结果：`sim/results/encoder_full/independent_numeric_check.json`。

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
| 读流量 | 243,776 B | 254,600 B |
| 普通 DMA 写流量 | 201,704 B | 201,704 B |
| 初始化写流量 | 160 B | 160 B |
| 统一写口总流量 | 201,864 B | 201,864 B |
| 峰值读带宽 | **32 B/cycle** | **32 B/cycle** |
| 峰值总写带宽 | **32 B/cycle** | **32 B/cycle** |
| 实际读带宽取值 | 0／1／32 B/cycle | 0／1／32 B/cycle |
| 实际总写带宽取值 | 0／1／4／32 B/cycle | 0／1／4／32 B/cycle |

FFN1 spill 共 1,600 tiles，读写流量仍各为 **1,600×32 B＝51,200 B**。本轮新增的 G_hi 共享 SRAM 中转流量为：

- G_hi 写：72 Entries×132 B＝**9,504 B**；
- G_hi 回读：72 Entries×132 B＝**9,504 B**。

因此相对 `b3aa490` 的 234,272／192,360 B，当前核心读写各增加 **9,504 B**；相对更早的 `resource_merge` 核心读流量 183,072 B、写流量 141,160 B，则各增加 60,704 B。b1 复用后没有额外重复 b1 流量。统一写口已经包含初始化写，普通写与初始化写只是总写入的分项，不能再次相加为 64 B/cycle。

## 6. 存储资源变化与当前 DC 实测

| 资源 | 原实现 | 当前实现 |
| --- | --- | --- |
| 原始 ACC65 FIFO | 32 项，合计 34,944 bit，含原元数据 | **已删除** |
| 原始 ACC65 宽读取 MUX | 32 项宽数据选择 | **已删除** |
| Q8.8 response FIFO | 无 | 8×308 bit＝2,464 bit |
| 转换误差／有效位侧带 | FIFO 内随原始 ACC 保存 | 4,616 bit |
| 低半段 spill 数据区 | 无 | 共享 SRAM 地址空间 4 KiB |
| 高半段 spill 数据区 | 无 | 共享 SRAM 地址空间 18 KiB |
| G_hi 中转区 | 无 | 共享 SRAM 地址空间 36 KiB |
| G_hi Entry 串行缓冲 | 无 | 1,024 bit code＋32 bit scale，另有少量控制 |
| b1 本地存储 | 16×256 bit | 保持 16×256 bit，增加跨任务复用控制 |

新 response FIFO 与侧带合计 **7,080 bit**，相对原 34,944 bit FIFO 少 **27,864 bit**；本轮另新增 1,056 bit Entry 数据缓冲和少量计数器。所有 spill／G_hi 数据区都是既有共享 SRAM 的地址分配，不等于新增私有 SRAM 宏。

当前完整顶层已在 SMIC40 HVT、TT／1.10 V／25 ℃、6.667 ns 条件下重新完成 DC，批次为 `run_20261109_021910`，状态为 `passed`。与连续化前 `run_20261108_214022` 的同口径结果直接比较如下：

| 面积项 | 连续化前 | 当前实测 | 变化 |
| --- | ---: | ---: | ---: |
| 组合逻辑 | 0.776210136670 mm² | **0.781502472600 mm²** | ＋0.005292335930 mm² |
| 非组合逻辑 | 0.538736178950 mm² | **0.545875086696 mm²** | ＋0.007138907746 mm² |
| **标准单元合计** | **1.314946315620 mm²** | **1.327377559296 mm²** | **＋0.012431243676 mm²，＋0.945380%** |
| 已计价 SRAM 宏 | 0.784385736328 mm² | **0.784385736328 mm²** | 0 |
| **Total cell area** | **2.099332051948 mm²** | **2.111763295624 mm²** | **＋0.012431243676 mm²，＋0.592152%** |

实测总面积落在改造前预估的 **2.110～2.117 mm²** 区间内。`u_ffn1_gelu` 层次面积由 0.1439588816 mm² 增至 **0.1566403781 mm²**，增加 **0.0126814965 mm²**，是主要增量来源；其他模块存在少量映射波动，所以该值与全顶层净增量不完全相等。

当前仍包含 **264 个 `RAMSP128X16`＋16 个 `RAMTP128X16`**，FFN1 spill／G_hi 没有新增私有 SRAM 宏。512 KiB 共享 SRAM 按零面积黑盒排除，E203 未例化，因此上述数值不是完整 SoC 或最终 die 面积。

主时钟 setup 为 **WNS＝0.00 ns、TNS＝0.00 ns、0 条违例**；仍有 8 条显示精度级 hold 余项、13 条 max-transition 和 29 条 min-capacitance 余项，因此只能宣称 **pre-layout 150 MHz setup 收敛**，不能宣称完整 signoff。

完整面积分解与复现路径见 `attention_top/DC_AI_Engine_当前顶层面积报告.md`。本地 DC 报告目录为 `results/dc_full_encoder_smic40_150MHz/run_20261109_021910/`。

## 7. 更新后的完整泳道图

![KWT-1 完整单层 Encoder RTL 泳道图](../sim/results/encoder_full/full_encoder_swimlane.png)

泳道图使用 `sim/results/encoder_full/timeline.json` 的真实任务窗口，覆盖初始 X／Wq 装载至 LN2 完成的 **17,571-cycle** 口径。图中包括：

- Attention、AWc、两次残差与 LN，以及连续化的 FFN1_hi／FFN2_hi；
- FFN1 Q8.8 spill 写与 DMA 回读、真实 GELU RTL、bias、量化、G_hi 写共享 SRAM 和 AB0 回载；
- AB0／AB1／WB0／WB1 的读写数据名与分组窗口；
- DMA 从共享 SRAM 读取的权重、偏置、残差、LN 参数、spill 和 G_hi；
- 共享 SRAM 逐周期读／写字节曲线及 Bank 冲突标记。

任务色块表示首次至末次活动窗口，包含等待和反压，不代表模块持续满负荷；非连续读写以内部竖条纹表示。

覆盖检查结果：

- 核心窗口：9,261 次共享 SRAM 读授权、243,776 B，遗漏 0、重复或无效覆盖 0。
- 含初始装载窗口：9,917 次读授权、254,600 B，遗漏 0、重复或无效覆盖 0。
- 两种口径下 AB0／AB1／WB0／WB1 的全部读写标注遗漏均为 0。

原始数据与脚本：

- `sim/results/encoder_full/summary.json`：周期和数值核心统计。
- `sim/results/encoder_full/traffic.csv`：逐周期流量与地址。
- `sim/results/encoder_full/traffic_summary.json`：核心窗口汇总。
- `sim/results/encoder_full/traffic_summary_with_init.json`：含初始装载汇总。
- `sim/results/encoder_full/sram_read_annotation_coverage.json`：SRAM 读标注覆盖检查。
- `sim/results/encoder_full/buffer_annotation_coverage.json`：Buffer 标注覆盖检查。
- `tools/plot_full_encoder_swimlane.py`：绘图脚本，可用 `FULL_RESULT_DIR` 选择结果目录。

## 8. 当前共享 SRAM 映射

```text
FFN1_hi Q8.8 spill  0x4D000..0x51800，9 个线性 group，共 18 KiB
G_hi MXFP8          0x55000..0x5E000，72 Entries，地址跨度 36 KiB
原始 X Q8.8         0x61000..0x64200
X1 Y Q8.8           0x64200..0x67400
LN2 Y Q8.8          0x67400..0x6A600
W1/W2 交错源区       0x6C000..0x7C000
  W1                codes +0，scale +64，基址 0x6C000
  W2                codes +32，scale +96，基址 0x6C020
b1 Q8.8             0x7C000 起，256×16 bit＝512 B
LN2 Entry           0x7C400..0x7E340
FFN1_lo Q8.8 spill  0x7E400..0x7F400，双 slot，共 4 KiB
```

W1／W2 在启动前已经预加载到共享 SRAM，核心阶段只执行共享 SRAM 到 WB 的装载，不发生运行时 Host 重装。

## 9. 本轮回归结果

| 回归 | 结果 | 周期／规模 | 数值与协议 |
| --- | --- | --- | --- |
| 完整 Encoder 标准 `make regression` | PASS | 16,912 cycles | 冻结周期／流量基线一致 |
| 完整 Encoder＋独立整数 Golden | PASS | 真实 `sample00_down`、第 0 层 | 全部已比较项目 0 失配 |
| AB／WB 同 Bank 冲突检查 | PASS | 全层逐周期 | 冲突 0 |
| SRAM 读写带宽检查 | PASS | 全层逐周期 | 峰值读／写均 32 B/cycle |
| SRAM 读标注覆盖 | PASS | 核心及含初始装载两种口径 | 遗漏 0、重复或无效覆盖 0 |
| AB／WB 标注覆盖 | PASS | 核心及含初始装载两种口径 | 遗漏 0 |

FFN1_hi 的实测反压统计为：`issue_stall=0`、`issue_group_credit_stall=0`、spill／bias SRAM DMA stall＝0；剩余阻塞主要为 `response_downstream_stall=587` 和 `credit_blocked_read=421`。因此高半段已经消除任务分组与 spill 信用限制，但下游数值路径和 579-cycle AB0 回载仍是显式开销。

结果目录：`sim/results/encoder_full/`。
反压统计：`sim/results/encoder_full/ffn1_backpressure.json`。
既有独立 FFN 满速／随机反压回归分别为 3,427／3,584 cycles 且 0 失配；本轮标准回归针对完整 Encoder，未重新运行这两个独立套件。

## 10. 验收边界与后续工作

- 当前已完成单个真实输入的 12 层逐层链接回归；仍需多样本回归和全网精度复扫。
- 当前 12 层结果为逐层独立启动求和，仍需实现单门铃连续 12 层调度，以及 Patch Projection、位置编码、class token 和分类头。
- 16,912／17,571 cycles 是行为级逐周期 RTL 实测结果，不是物理布局布线后的 signoff 延迟。
- 当前直接调度版本已完成 DC，实测 Total cell area 为 **2.111763295624 mm²**，150 MHz pre-layout setup 已收敛；该结果不包含 E203／序列器，也不是布局布线后的签核结果。
- 后续若继续优化，应基于实测优先评估下游 response／GELU 阻塞和 579-cycle G_hi 回载，而不是恢复已删除的原始 ACC65 FIFO。
- 后续仍需布局布线、寄生参数提取和物理时序复核，才能确认最终 PPA 与 signoff 状态。

## 11. 真实 E203＋共享 SRAM 任务序列器验收

在第 1～10 节直接调度基线之外，已新增真实 E203 RTL 控制链路。ITCM 固件执行 custom-3 NICE 指令，经 `e203_subsys_nice_core`、CPU LSU 和外部 mem ICB 访问序列器 CSR；硬件任务序列器从共享 SRAM 的 `0x7F800..0x80000` 读取 16 项描述符，并驱动同一套 Encoder 数据通路。CPU 复位释放后，测试平台只观察，不再驱动任何算子控制信号。

| 验收项 | 结果 |
| --- | ---: |
| 总体状态 | **E203_RTL_ENCODER_PASS** |
| 共享 SRAM 描述符读取 | 64 次，地址全部合法 |
| LN1 Y Q8.8／Entry codes／scales | 6,336／50／50，失配 **0／0／0** |
| LN2 Y Q8.8／Entry codes／scales | 6,336／50／50，失配 **0／0／0** |
| PV 前 P／V Buffer 原始字节 | 失配 **0／0** |
| doorbell→done | **18,148 cycles，120.986667 µs @150 MHz** |
| 初始 X／Wq 装载后核心 | **17,478 cycles，116.520000 µs @150 MHz** |
| CPU 复位释放→完成响应 | **18,178 cycles，121.186667 µs @150 MHz** |

V 的 K-block 列布局 FP32 写回已从每元素 4 B／16 拍优化为每列四行 16 B／4 拍，V 所在阶段由 **6,570 降至 1,962 cycles**，单层核心和 doorbell→done 均减少 **4,608 cycles**。随后 Q／K 普通行布局复用 writer FIFO 中两个水平相邻 tile，每四拍完成两个 tile 的 32 B 合并写，奇数列 tile 保留单 tile 路径。Q 阶段由 **1,624 降至 875 cycles**，K 阶段由 **1,674 降至 1,173 cycles**，V 阶段保持 **1,962 cycles**，单层核心再减少 **1,250 cycles**。

| E203 优化版本 | 单层核心 | doorbell→done | 与直接调度核心差距 |
| --- | ---: | ---: | ---: |
| 初始版本 | 23,336 cycles | 24,006 cycles | 6,424 cycles |
| V 16 B 合并写 | 18,728 cycles | 19,398 cycles | 1,816 cycles |
| **Q／K 32 B＋V 16 B 合并写** | **17,478 cycles** | **18,148 cycles** | **566 cycles** |

普通布局双 tile 写没有增加 writer FIFO 深度、位宽、寄存器阵列、SRAM 宏、描述符或量化器；可能增加第二个 128 bit 行数据选择 MUX、两项并行读取／拼接、双弹出计数和第二项元数据选择逻辑。计数器位宽不变，32 B 拼接主要是布线。包含 E203／序列器的顶层尚未重新运行 DC，因此当前不能给出净面积变化或精确面积数字。

E203 验收结果见 `sim/results/e203_run/summary.json`，控制与描述符设计见 `docs/E203共享SRAM任务序列器设计.md`。新增链路验收后，原 `make regression` 已重新通过：直接调度核心仍为 **16,912 cycles／112.746667 µs**，独立整数 Golden 和冻结周期／流量基线均未退化。

完整 12 层逐层链接回归同步通过，状态为 **KWT1_12LAYER_RTL_PASS**。每层直接调度均为 16,912 cycles，E203 核心均为 17,478 cycles，doorbell→done 均为 18,148 cycles；12 层累计 E203 核心为 **209,736 cycles／1.39824 ms**，doorbell→done 为 **217,776 cycles／1.45184 ms**，boot→complete 为 **218,136 cycles／1.45424 ms**。各层独立整数 Golden 与 E203 数值检查均通过，结果见 `sim/results/kwt1_12layer/summary.json`。
