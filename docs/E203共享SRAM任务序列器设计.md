# E203＋共享 SRAM 任务序列器设计

## 1. 目标与边界

本设计使用真实 `e203_cpu_top` RTL 执行固件，通过 custom-3 NICE 指令启动和查询完整 Encoder。E203 只提交描述符基址并读取状态，不参与数值计算，也不在计算过程中由 C++ 测试平台代替它驱动控制信号。

共享 SRAM 地址 `0x7F800..0x80000` 保存 16 个阶段描述符，每项 128 B，共 2 KiB。输入、权重、LN 参数和描述符均在启动前预加载；启动后描述符读取经过共享 SRAM 原有读仲裁体系，不能通过层次引用直接取数。

## 2. 控制链路

```text
ITCM 固件
  → E203 custom-3 DOORBELL(rs1=0x7F800)
  → e203_subsys_nice_core
  → CPU LSU → 外部 mem ICB
  → 序列器 doorbell CSR（0xA007FFE0）
  → 共享 SRAM 读取阶段描述符
  → 并行驱动 MXE／writer／quant／fill／Softmax／N6／FFN1
  → 完成条件汇合
  → 下一阶段或 DONE
  → E203 custom-3 STATUS 轮询
  → CPU LSU → 外部 mem ICB → STATUS CSR（0xA007FFE4）
  → E203 写完成标志到仿真端点（0xA007FFF0）
```

custom-3 NICE 请求经 `e203_subsys_nice_core` 和 CPU LSU 转换为外部 mem ICB 事务；集成顶层按地址选择序列器 CSR 或完成端点。该控制路径只承载 doorbell、状态和完成标志，不承载矩阵数据。

## 3. 描述符格式

每项 32 个 little-endian 32-bit word，未使用字必须写 0。

| Word | 含义 |
| --- | --- |
| 0 | 控制位，见下表 |
| 1 | GEMM：`m[15:0]`、`n[31:16]` |
| 2 | GEMM：`k[15:0]`、Activation Entry offset `[31:16]` |
| 3 | GEMM row-group offset `[15:0]`；量化目标 Entry `[23:16]` |
| 4 | FP32 writer 基址 |
| 5 | FP32 writer 字节数，用于配置检查 |
| 6 | 量化源基址 |
| 7 | 量化行数 `[15:0]`、K block 数 `[31:16]` |
| 8 | 量化源可用量偏移 |
| 9 | 量化虚拟目标基址 |
| 10 | Weight Fill 源基址 |
| 11 | Weight block count `[15:0]`、目标 Entry `[23:16]`、目标 Bank `[24]` |
| 12 | Activation Fill 源基址 |
| 13 | Activation block count `[15:0]`、目标 Entry `[23:16]`、目标 Bank `[24]` |
| 14 | N6 参数基址 |
| 15 | N6 残差 X 基址 |
| 16 | N6 Y 写回基址 |
| 17 | N6 Entry 写回基址 |
| 18 | FFN1 bias 基址 |
| 19 | FFN1 Q8.8 spill 基址 |
| 20 | FFN1 G_hi 共享 SRAM 基址 |
| 21 | FFN1 row-group base `[7:0]`、目标 Entry `[15:8]`、Entry count `[23:16]` |
| 22～30 | 保留，写 0 |
| 31 | 描述符 ID／调试标签 |

### 3.1 Word 0 控制位

| Bit | 名称 | 含义 |
| ---: | --- | --- |
| 0 | GEMM_EN | 配置并启动一个 GEMM |
| 1 | WRITER_EN | 配置 FP32 MXE 写回 |
| 2 | QUANT_EN | 配置一个量化任务；清零不会中止上一阶段未完成任务 |
| 3 | QUANT_WAIT | 阶段退出前等待量化任务完成 |
| 4 | WEIGHT_FILL_EN | 启动 Weight Buffer 装载并等待完成 |
| 5 | ACT_FILL_EN | 启动 Activation Buffer 装载并等待完成 |
| 6 | N6_START | 启动一次残差＋LN；GEMM 发射等待参数就绪 |
| 7 | N6_WAIT | 阶段退出前等待 N6 与写回完成 |
| 8 | FFN1_START | 启动 FFN1＋bias＋GELU＋量化链并等待完成 |
| 9 | SOFTMAX_EN | GEMM 每个四行组先启动 Softmax |
| 10 | WAIT_SOFTMAX_DONE | 等待 100 个 Softmax Entry 完成 |
| 11 | WAIT_P_HI | 等待 Softmax 高半 36 行可用 |
| 12 | DESC_LAST | 本阶段完成后置总 DONE |
| 13 | SET_BANKS | 装载描述符中的 Buffer 读 Bank |
| 14 | QUANT_WEIGHT | 量化源采用权重／K-block 布局 |
| 15 | QUANT_DST_WEIGHT | 量化结果写 Weight Buffer，否则写 Activation Buffer |
| 16 | QUANT_DST_BANK | 量化目标 Bank |
| 17 | QUANT_WAIT_WRITER | 量化请求受 FP32 writer 可用量约束 |
| 18 | N6_ENTRY_TO_SRAM | N6 Entry 写共享 SRAM；同时采用 LN2 完成计数 |
| 19 | N6_DST_BANK | N6 Entry 目标 Bank |
| 20 | FFN_G_SRAM_MODE | FFN1 高半 G Entry 写共享 SRAM |
| 21 | FFN_DST_BANK | FFN1 低半目标 Bank |
| 22 | FFN_FILL_ENABLE | FFN1 低半直接填 Activation Buffer |
| 23 | FX16 | MXE 结果送 FX16／ACC65 消费路径 |
| 24 | V_LAYOUT | FP32 writer 使用 V 的 K-block 列布局 |
| 25 | GEMM_ACT_BANK | MXE Activation 读 Bank |
| 26 | GEMM_WEIGHT_BANK | MXE Weight 读 Bank |
| 27～31 | 保留 | 写 0 |

## 4. 阶段序列

| 阶段 | 主要并行任务 | 阶段退出条件 |
| ---: | --- | --- |
| 0 | X→AB0、Wq→WB0 | 两个 Fill 完成 |
| 1 | Q GEMM／写回、Wk→WB1 | GEMM、writer、Fill |
| 2 | K GEMM／写回、Q 量化、Wv→WB0 | 全部完成 |
| 3 | V GEMM／写回、K 量化 | 全部完成 |
| 4 | QKᵀ＋Softmax、V 量化 | GEMM、量化、100 个 P Entry |
| 5 | PV_lo／写回／A_lo 量化 | 三者完成且 P_hi 就绪 |
| 6 | PV_hi／写回／A_hi 量化 | GEMM＋writer；量化跨阶段继续 |
| 7 | A_hi 量化、Wc→WB0 | 量化与 Fill 完成 |
| 8 | N6 LN1＋Wc GEMM | LN1、400 次 Y 写回及 GEMM 完成 |
| 9 | W1→WB0 | Fill 完成 |
| 10 | FFN1_lo0、W2→WB1 | FFN 链、GEMM、Fill 完成 |
| 11 | FFN1_lo1 | FFN 链与 GEMM 完成 |
| 12 | FFN1_hi 连续流、G_hi 写 SRAM | FFN 链与 GEMM 完成 |
| 13 | G_hi→AB0 | Activation Fill 完成 |
| 14 | N6 LN2＋FFN2_lo | 仅等待 GEMM；LN2 跨阶段继续 |
| 15 | FFN2_hi | GEMM、LN2、800 次 Y＋50 次 Entry 写回完成 |

## 5. FP32 写回与量化同步

不再由 C++ 缓存完整矩阵。MXE 每个 4×4 FP32 tile 被序列器捕获后，按目标布局执行细粒度写回，写口仍使用共享 SRAM 的 32 B 数据／strobe 接口。

- 普通行布局：地址仍为 `base+(row*n+col)*4`。偶数列 tile 启用水平相邻双 tile 模式，从既有 writer FIFO 同时读取当前项和下一项；每对 tile 4 拍，每拍拼接两个 tile 的同一行，写 8 个 FP32，即 32 B 有效数据和 32 B strobe。奇数列 tile 保留原单 tile 路径，每 tile 4 拍、每拍 16 B。
- V 布局：`base+((row/32)*n+col)*128+(row%32)*4`，每 tile 4 拍，每拍选择一列并写该列连续四行的 4 个 FP32，即 16 B 有效数据和 16 B strobe。四行组的起始地址按 16 B 对齐，另一侧 16 B 由 strobe 保留，不需要读改写。
- 每个 tile 或水平相邻 tile 对的全部写事务被接受后，更新对应四行组的可用字节数；双 tile 模式只在第二项写完后推进量化可用量。
- 非权重量化等待对应完整四行组；权重量化等待对应完整 K-block。
- tile 写缓冲未排空时收到新 tile 属于协议错误，仿真必须报错，不能静默覆盖。

V 布局已由初版的每元素 4 B／16 拍写回优化为每列 16 B／4 拍写回，不新增 tile FIFO 或 SRAM，只增加 128 bit 四行取同列的组合选择与拼接逻辑；原单元素动态移位逻辑被删除，`writer_beat` 由 4 bit 缩为 2 bit。

普通行布局随后实现了 Q／K 水平相邻 tile 的 32 B 合并写。该路径复用原 writer FIFO 的两项，不增加 FIFO 深度、位宽、寄存器阵列或 SRAM 宏；可能增加的面积来自第二个 128 bit 行数据选择 MUX、两项并行读取／拼接、双弹出计数及第二项元数据选择逻辑。计数器位宽不变，32 B 拼接本身主要是布线。包含 E203／序列器的顶层尚未重新运行 DC，因此净面积变化尚未定量。描述符预取仍未实施。

## 6. 完成与错误语义

- GEMM：所有指令发射且所有预期输出 tile 返回。
- writer：所有预期 tile 的全部布局相关写事务均被共享 SRAM 接受。
- quant：所有请求完成且 Buffer packer 完成。
- N6：LN1／LN2 各检查 800 个 Y beat 和 50 个 Entry；共享 SRAM 总计 800 次 Y 写，LN2 另有 50 次 Entry 写。
- FFN1：`done`、离开 `busy`，且输出 Entry 数达到描述符配置。
- 任何 quantizer、packer、DMA、Softmax、N6、FFN1 或 writer 协议错误均置 sticky error，序列器进入 ERROR，不继续启动新阶段。
- STATUS bit0 为 busy，bit1 为 done，bit2 为 error；其余位提供当前阶段和错误码，便于固件及仿真诊断。

## 7. 计时口径

1. `doorbell_to_done`：E203 DOORBELL 被接受到序列器 DONE。
2. `core_cycles`：初始 X／Wq 装载完成后至 LN2 完成，用于和原 16,912-cycle 核心口径比较。
3. `boot_to_complete`：复位释放至 E203 完成标志写响应被接受，包含启动、固件取指、doorbell、描述符解析、全部计算和 STATUS 轮询。
4. 150 MHz 时间按 `cycles/150` µs 换算；必须同时给出 cycles，不能只报告时间。

## 8. 验证要求

- E203 ITCM 中执行真实 RV32 指令和 custom-3 NICE 指令。
- 启动后测试平台只观察，不驱动 MXE、量化、Fill、N6 或 FFN 控制。
- 描述符确实由共享 SRAM 读取，检查 64 次读地址均落在 `0x7F800..0x80000`。
- Q／K／V 和 Softmax P 的中间结果，以及进入 PV 前的 AB0／WB0 原始 Entry 内容，与直接调度基线一致。
- LN1／LN2 各 6,336 个有效 Q8.8 输出、50 个 MXFP8 Entry codes 和 scales 与已验收基线逐位一致。
- 所有协议错误、tile 丢失、重复输出及共享 SRAM 越界均为 0。
- 保留原 `make regression` 作为对照，不用新结果覆盖旧基线，直到新链路独立验收通过。

## 9. 实测验收结果

2026-11-09 已在 WSL Ubuntu 22.04／Verilator 中通过完整第 0 层、真实 `sample00_down` 输入的端到端验收，机器可读结果见 `sim/results/e203_run/summary.json`。

| 项目 | 实测结果 |
| --- | ---: |
| 验收状态 | **E203_RTL_ENCODER_PASS** |
| 描述符读取 | 64 次，全部来自共享 SRAM |
| LN1 Y／Entry codes／scales 失配 | **0／0／0** |
| LN2 Y／Entry codes／scales 失配 | **0／0／0** |
| PV 前 P／V Buffer 字节失配 | **0／0** |
| 完成状态 | 2（DONE，无 ERROR） |
| doorbell→done | **18,148 cycles，120.986667 µs @150 MHz** |
| 初始 X／Wq 装载后核心 | **17,478 cycles，116.520000 µs @150 MHz** |
| CPU 复位释放→完成响应 | **18,178 cycles，121.186667 µs @150 MHz** |

V 的 FP32 写回已从每元素 4 B／16 拍优化为每列四行 16 B／4 拍，V 所在阶段由 **6,570 降至 1,962 cycles**，单层核心和 doorbell→done 均减少 **4,608 cycles**。随后 Q／K 普通行布局实现水平相邻双 tile 的 32 B 合并写：Q 阶段由 **1,624 降至 875 cycles**，K 阶段由 **1,674 降至 1,173 cycles**，V 阶段保持 **1,962 cycles**，单层核心再减少 **1,250 cycles**。

直接调度基线已重新执行 `make regression`，独立整数 Golden 和冻结周期／流量检查均通过，仍为 **16,912 cycles／112.746667 µs**。E203 当前核心口径比直接调度多 **566 cycles**；剩余已识别开销主要来自逐阶段描述符读取，描述符预取尚未实施。

完整 12 层逐层链接回归也已通过，每层均同时通过直接调度独立整数 Golden 和真实 E203 验收。累计结果为：直接调度核心 **202,944 cycles**，E203 核心 **209,736 cycles／1.39824 ms**，doorbell→done **217,776 cycles／1.45184 ms**，boot→complete **218,136 cycles／1.45424 ms**。该结果仍是逐层独立启动求和，不是单门铃连续 12 层调度。
