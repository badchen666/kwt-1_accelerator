# KWT-1 计算流程：当前实现与待实现项

## 1. 文档口径

本文对应当前 `attention_top/` 与 `vxe_design/` 联合工程。当前已增加完整单层 Encoder 回归，真实 RTL 覆盖 Attention、AWc、FFN1／FFN2、两次残差、两次 LayerNorm、量化和共享 SRAM 写回；**只有 exact-erf GELU 算术仍由软件执行**。

必须区分三种“已实现”：

- **RTL 已集成**：由真实硬件模块执行，并通过逐周期仿真和独立数值 Golden。
- **软件模型已验证**：用于数值或时序建模，不代表已有对应硬件 RTL。
- **待实现／待集成**：完整 KWT-1 硬件链路仍缺少的功能。

当前完整单层结果使用一个真实 KWT-1 第 0 层输入，不能外推为完整 12 层或 4,445 条硬件测试集已经通过。

## 2. KWT-1 总流程与实现状态

KWT-1 为 12 层、单头、`d_model=64` 的 Keyword Transformer。单条输入为 1 秒、16 kHz 语音，主机 MFCC 输出 98×40，拼接 class token 后序列长度为 99，最终输出 12 个 logits。

| 顺序 | 计算阶段 | 数学规模 | 当前状态 | 说明 |
| ---: | --- | --- | --- | --- |
| 0 | 音频与 MFCC | 16000 采样点→98×40 | **主机／软件已有，片上未实现** | 赛题允许时继续由主机完成 |
| 1 | Patch Projection＋bias | 98×40 @ 40×64→98×64 | **待 RTL 集成** | 可复用 MXE，但需 K=40 配置、bias 和输入排布 |
| 2 | class token 拼接＋位置编码 | 98×64→99×64 | **待实现／可由主机预装** | 当前回归直接装载形成的 X |
| 3 | Q／K／V 投影 | 3×(99×64 @ 64×64) | **RTL 已集成** | X、Wq、Wk、Wv 离线 MXFP8；FP32 结果写回 |
| 4 | QKᵀ／8 | 99×64 @ 64×99→99×99 | **RTL 已集成** | ACC65 直接转 SQ8.8，S 不写共享 SRAM |
| 5 | 行 Softmax | 99 行×99 列 | **RTL 已集成** | FX16 exp／求和／倒数／归一化 |
| 6 | P 的 MXFP8 编码 | 99×99，396 有效 Block | **RTL 已集成** | 100 Entry 直写 AB0，无共享 SRAM 中转 |
| 7 | PV | 99×99 @ 99×64→99×64 | **RTL 已集成** | 分为 PV_lo 64 行与 PV_hi 35 行，A 按四行组流式量化 |
| 8 | 注意力输出投影＋bias | 99×64 @ 64×64→99×64 | **RTL 已集成** | AWc ACC65→Q8.8，流式加 bc |
| 9 | 残差 1＋LayerNorm 1 | 99×64 | **RTL 已集成** | 加原始 X；输出 X1 Q8.8 与 50 个 MXFP8 Entry |
| 10 | FFN 第一层＋bias | 99×64 @ 64×256→99×256 | **RTL 已集成** | N=256，四个行 chunk，FP32 Packer 后流式加 b1 |
| 11 | 精确 erf GELU | 99×256 | **软件模型已接入，RTL 待实现** | 输入来自真实 RTL FFN1＋b1；8 lane、II=1、4 拍释放时序模型 |
| 12 | FFN 第二层＋bias | 99×256 @ 256×64→99×64 | **RTL 已集成** | K=256，ACC65→Q8.8，流式加 b2 |
| 13 | 残差 2＋LayerNorm 2 | 99×64 | **RTL 已集成** | 残差使用 X1；输出 Y2 Q8.8 与 50 个 Entry |
| 14 | 12 层逐层调度 | 12×Encoder | **待实现** | 需要权重地址、层状态、Buffer 所有权和固件控制 |
| 15 | 取 class token＋分类头＋bias | 1×64 @ 64×12→1×12 | **待实现／可主机完成** | 计算量仅 768 MAC，可由主机或小矩阵模式执行 |
| 16 | argmax | 12 logits | **软件已有** | 通常由主机完成，无需独立加速器 |

## 3. 当前已经实现的硬件能力

### 3.1 矩阵、向量与存储数据通路

- 4 个 MXE，每个 4 lane，共 16 lane；每个 Block 归约 32 个 MXFP8 元素。
- MXE 支持 N=256 的 64 个列块和 K=256 的 8 个 K-block，列标签和回卷逻辑已扩展。
- Activation／Weight 各一套双 Bank 复用 Buffer，支持 DMA 预取和量化结果直写。
- 512 KiB 共享 SRAM 行为模型，聚合计数为 32 B/cycle 读＋32 B/cycle 写。
- FP32→MXFP8 通用量化器，支持双 outstanding、独立 data／scale 写回和 Entry 直写。
- AWc／FFN2 的 ACC65 可直接转 Q8.8，避免 FP32 往返。
- 两套残差分别实现 `AWc+bc+X` 和 `FFN2+b2+X1`；FFN1 bias 则位于 FP32 Packer 后。
- 两次 LayerNorm 复用 Q8.8 四 Slot 数据通路，并生成 signed MXFP8 Entry。
- DMA 核心、描述符解析、NICE 控制、读写仲裁和 Weight／Activation／Quant 适配器。

### 3.2 Attention 本地通路

```text
16×ACC65
   │  输出格式选择
   ├──普通 GEMM──> 原 FP32 Packer
   │
   └──QK─────────> 16×SQ8.8
                     │
                     ▼
              128 项 S Vector FIFO
                     │
                     ▼
          行最大值→8 路 exp→行和
                     │
                     ▼
             单套 4 路倒数＋128 项 Exp FIFO
                     │
                     ▼
          8 路归一化→概率双 Buffer
                     │
                     ▼
          本地 E8M0 scale＋8 路 E4M3 编码
                     │
                     ▼
          1024-bit data＋32-bit scale Entry → AB0
```

这条通路消除了 QK FP32 写回、P FP32 写回、P 共享 SRAM 读取和 P 通用量化器请求。

### 3.3 完整单层数据流与 GELU 边界

```text
Attention → A(MXFP8) → AWc → ACC65/Q8.8 → +bc+X → LN1
   → X1(Q8.8＋MXFP8) → FFN1 → FP32+b1
   → [软件 exact-erf GELU；8 lane、II=1、4 拍释放]
   → G(MXFP8) → FFN2(K=256) → ACC65/Q8.8 → +b2+X1 → LN2
   → Y2(Q8.8＋MXFP8 Entry)
```

GELU 的软件计算直接消费 RTL FFN1＋bias FP32 位型，不是用软件 FFN1 替代硬件。主机 wall time 不计入硬件周期；但未来 GELU RTL 必须重新证明数值、周期和面积。

## 4. 当前实测证据

### 4.1 完整单层 Encoder

| 阶段 | 实测 cycles | 150 MHz 时间 |
| --- | ---: | ---: |
| Attention＋AWc＋残差 1＋LN1 | 7,993 | 53.286667 µs |
| FFN1＋bias＋软件 GELU 时序＋G 量化 | 9,303 | 62.020000 µs |
| FFN2＋残差 2＋LN2 | 3,309 | 22.060000 µs |
| **完整单层核心** | **20,605** | **137.366667 µs** |

核心口径为 cycle 3565→24170，不含测试平台复位及初始 X／Wq 预装。FFN1 四个 chunk 分别为 2,465／1,721／1,209／261 cycles。

独立数值 Golden 已覆盖：

- FFN1＋bias 和软件 GELU 各 25,344 个 FP32 位型，均零失配。
- G 的 792 个 MXFP8 Block，codes／scales 均零失配。
- LN1／LN2 各自 6,336 个 ACC65、Q8.8、残差和 Y，均零失配。
- LN1／LN2 各 50 个 Entry，data／scale 均零失配。
- 残差 2 明确使用捕获的 RTL X1，而非原始 X。

共享 SRAM 核心读／写流量为 320,928／259,560 B，峰值读／写均为 32 B/cycle。详细结果见 `vxe_design/results/KWT-1单层Encoder_RTL验收报告.md`。

### 4.2 默认 Attention 与独立 N6 回归

| 项目 | 当前结果 |
| --- | ---: |
| 单层 Attention 核心周期 | 6,758 cycles |
| 150 MHz 核心时间 | 45.053333 µs |
| Softmax P Entry | 100，全部写 AB0 |
| P 共享 SRAM 流量 | 0 B |
| 默认 packaged regression | 数值、协议、周期和 P Entry 全部通过 |
| 独立 N6 总周期 | 894 cycles（含参数预载） |
| 独立 N6 数值 | ACC65／Q8.8／残差／LN／50 Entry 全零失配 |

默认 Attention 的旧双倒数性能门限仍不满足：最大 Group II＝55、QK credit stall＝51。该性能状态保留，不与数值通过混为一谈。

## 5. 完整 KWT-1 软件验证已经覆盖什么

独立的全网 bit-exact 软件模型已经跑过 4,445 条测试样本，覆盖 12 层计算。其中 Attention 使用与当前 RTL 相同的 ACC65→SQ8.8→FX16 Softmax→MXFP8 P→PV 数值路径，其他 GEMM 使用已有 bit-exact MXFP8 路径；LayerNorm、GELU 和 bias 仍由高精度主机模型执行。

| 指标 | 软件全集结果 |
| --- | ---: |
| 当前数值路径 Top-1 | 4,349／4,445＝97.84026997% |
| 原始 FP／E0 Top-1 | 4,353／4,445＝97.93025872% |
| 准确率下降 | 0.08998875 个百分点 |
| 赛题允许下降 | 2 个百分点 |
| 判定 | 软件数值精度满足要求 |

这些结果证明冻结软件数值路径的精度，但不能替代 GELU RTL、完整 12 层控制或多样本硬件仿真。

## 6. 待实现工作的推荐拆分

### P0：补齐 GELU RTL 并扩展单层验收

1. 冻结 GELU 硬件近似、位宽、LUT／分段方法与误差预算。
2. 实现 8 lane、II=1 的 GELU RTL，替换当前软件算术，保持或重新审核 4 拍释放时序。
3. 对 GELU 及后续 FFN2／LN2 做逐位或误差门限回归，并重新统计完整单层周期。
4. 增加更多真实输入，检查 Q8.8 量程、LN 方差和 MXFP8 饱和边界。
5. 优化 FFN1＋G 阶段；当前 9,303 cycles 是单层最大阶段。

### P1：扩展到 12 层和端到端输入输出

1. 增加 Patch Projection、位置编码和 class token 的输入形成路径，或明确由主机预装。
2. 实现层号、权重基址、描述符序列和 Buffer 所有权固件。
3. 接入真实 E203 固件流程；当前顶层由 C++ 模型驱动 NICE，并未例化 E203。
4. 增加 class token 读取和分类头，或定义清晰的主机协作接口。
5. 完成多层中间激活复用，避免每层依赖测试平台重新预装。

### P2：系统验收与 PPA 闭环

- 完整 12 层 RTL 单样本回归，再扩展到多样本和 4,445 条测试集。
- 统一检查 GELU 近似及全网最终 Top-1。
- 修正 SRAM 生成时钟约束和剩余 max-transition 问题。
- 在统一工艺、时钟和宏口径下完成包含 FFN／LN 新逻辑的完整 Encoder DC。
- 最后评估功耗、物理 SRAM 宏、拥塞和后端面积，不沿用旧 R9 顶层 PPA。

## 7. 当前结论

当前工程已用真实 RTL 跑通一个完整的 KWT-1 单层 Encoder 数据流，核心实测为 **20,605 cycles＝137.366667 µs@150 MHz**，独立数值检查全部零失配。唯一被明确建模而非 RTL 执行的层内算术是 exact-erf GELU。下一步的主要工作是 GELU RTL、单层多样本验证、12 层调度和完整端到端验收。
