# FP32→MXFP8 流式量化器 v2.0 修改与联调验证计划

版本：v2.0  
日期：2026-10-29  
执行目标：删除 v1.0 的 8 KiB 共享 FP32 Buffer，改为 ACT/K 流式缓存与 V 小型 tile 缓存；按数据在下一次 GEMM 中的角色写主存或权重乒乓缓存；完成与 MXE 的真实存储回环联调，并输出独立验收报告。

> 本文件是修改与验证计划，不代表 RTL 修改或联调已经完成。执行者必须按本计划实现、验证和提交证据，验收者独立复核后才能判定通过。

## 1. 背景、目标与边界

### 1.1 v1.0 需要替换的内容

现有量化器使用 `32×64×FP32＝8 KiB` 的共享 Buffer，能够完成数值量化，但不适合作为后续所有动态矩阵的统一缓存：

- 对 ACT/K 等按 32 元素分块即可处理的数据，缓存完整大矩阵 tile 没有必要。
- ACT 输出需要回主存，不能为了等待量化而覆盖当前正在使用的单行、非乒乓 activation Buffer。
- K/V 是下一次 GEMM 的 weight，应写权重复用乒乓 Buffer 的空闲 bank，而不是回主存后再搬一次。
- 旧版全矩阵地址存在阻断问题：1,614 个输出中有 1,084 个全局地址失配和 1,084 个重复地址；旧 V5 又通过软件字典或捕获重放绕开了真实地址路径。

因此，v2.0 不复用 `quant_fp32_buffer` 的 128×512-bit 存储组织，也不继承旧版局部行地址语义。

### 1.2 v2.0 架构目标

1. **ACT/K 流式量化**：使用两个 32 元素 FP32 block 乒乓，共 256 Byte，收齐一个 block 后即可求 absmax、scale 并编码。
2. **V 小 tile 量化**：使用单个 `32×16×FP32＝2 KiB` tile，收满后沿 token 方向量化 16 个 lane。
3. **按下一次 GEMM 的角色路由**：
   - 下一次作为 activation：MXFP8 数据和 scale 写主存，之后由主存读回 activation 行 Buffer。
   - 下一次作为 weight：组装成完整 16-lane WGT block，写权重复用乒乓 Buffer 的空闲 bank。
4. **保持数值规则不变**：复用现有 absmax、E8M0、E4M3 编码通路和软件规格，不改变 RNE、饱和、全零及特殊值策略。
5. **真实联调**：至少完成完整 99 行规模的 `X→Q,K→QKᵀ` 和 `P,V→PV`，实际经过主存写/读、activation 行 Buffer、权重 bank 写入和切换。
6. **可追溯验收**：量化数据、scale、地址逐位对比，MXE FP32 输出与启用相同动态量化规则的位精确软件模型逐位一致，原 MXE 32 项回归保持通过。

### 1.3 不在本任务范围内

- 不修改 MXE 内部点积、流式累加、LZA 和 finalizer 数值算法。
- 不实现 Softmax、LayerNorm、GELU 本身；P 的 FP32 输入可由 Softmax 模型或测试驱动器提供。
- 不重新量化 Wq/Wk/Wv/Wc/W1/W2 等静态权重；它们仍离线量化。
- 不运行 DC，不在本任务中给出频率、面积或功耗结论。
- 不把一次 QKᵀ/PV 联调通过等同于完整 KWT-1 硬件端到端推理完成。
- 不通过扩大测试容差、删除尾部用例或绕过真实存储路径获得通过结论。

## 2. v2.0 总体微架构

### 2.1 数据通路

```text
                         ┌──────────────────────────────┐
MXE FP32 输出            │ 流式量化与路由控制           │
（16 lane×FP32） ───────►│                              │
或 Softmax P FP32        │ ACT/K：2×32×FP32 block 乒乓  │
                         │        共 256 Byte           │
                         │                              │
                         │ V：32×16×FP32 tile，2 KiB    │
                         │                              │
                         │ absmax32 → E8M0 → 32×E4M3    │
                         └───────────┬──────────────────┘
                                     │
                    ┌────────────────┴────────────────┐
                    ▼                                 ▼
          下一次作为 activation             下一次作为 weight
          ACT：256 bit＋8 bit scale         WGT：4096 bit＋128 bit scale
                    │                                 │
                    ▼                                 ▼
              主存 data/scale 区             权重缓存 inactive bank
                    │                                 │
              主存读回/DMA                         行边界切换 bank
                    │                                 │
                    ▼                                 ▼
          activation 单行复用 Buffer                MXE weight 输入
                    └────────────────┬────────────────┘
                                     ▼
                                  MXE GEMM
```

### 2.2 缓存容量与保留模块

| 项目 | v2.0 组织 | 容量 | 用途 |
| --- | --- | ---: | --- |
| ACT/K FP32 block 乒乓 | `2×32×FP32` | 256 Byte | 一块收集、一块量化，避免整 tile 等待 |
| V FP32 tile | `32×16×FP32` | 2,048 Byte | 固定 16 个输出通道，收集 32 个 token 后沿 token 量化 |
| K WGT 组装寄存器 | `16×256 bit＋16×8 bit` | 528 Byte | 收齐 16 个 token lane 后一次写完整 WGT block |
| ACT 输出寄存器 | `256 bit＋8 bit` | 33 Byte/级 | 主存写握手；最终级数由实现冻结 |
| V WGT 组装寄存器 | `16×256 bit＋16×8 bit` | 528 Byte | 复用 K 的 WGT 输出组装逻辑 |
| 删除项 | `128×512 bit FP32` | 不再使用 8 KiB | 删除 `quant_fp32_buffer` 及其 8 读端口组织 |

上述容量是数据存储口径，不包含少量地址、有效位和控制寄存器。K 的 528 Byte 是输出协议所需的 lane 组装寄存器，不得误算成 FP32 输入缓存。

保留并复核以下现有数值模块：

```text
quant_block32
quant_absmax32
quant_scale_e8m0
quant_fp32_to_e4m3
```

禁止为了适配流式缓存改变量化公式。任何数值规则变化都必须先修改软件规格、重新生成黄金向量并重新评估模型精度。

### 2.3 为什么 ACT/K 可以流式，V 必须保留 2 KiB tile

- ACT 和 K 的 scale 都沿一行内连续 32 个元素产生；收齐 32 个 FP32 后，后续元素不影响该 block 的 absmax。
- V 在 PV 中的归约维是 token。一个输出通道的 scale 需要连续 32 个 token 的同一列数据，因此必须收齐 `32 token×16 输出通道`。
- V 的 2 KiB tile 是**量化前 FP32 数据**，不能用已经量化后的权重 SRAM 替代，否则无法得到正确的 absmax 和 scale。
- V 每收满并量化一个 `32×16` tile，就输出一个完整 WGT block，再复用该 tile 接收下一组数据。

## 3. 顶层事务与接口修改计划

具体信号名可在实现时微调，但全局坐标、地址、存储目标和信用语义不得改变。执行者需同步重写 `docs/INTERFACE.md` 和 `docs/DESIGN.md`，删除 v1.0 的 8 KiB Buffer 描述。

### 3.1 事务配置

每个事务至少锁存以下信息：

| 配置 | 说明 |
| --- | --- |
| `req_mode` | ACT、K_WGT、V_WGT；P/G/X/X₁/A/Q 均使用 ACT |
| `req_src_row_base` | 源矩阵全局起始行/token |
| `req_src_col_base` | 源矩阵全局起始列/特征 |
| `req_valid_rows` | 本事务有效行数，支持 1～32 |
| `req_valid_cols` | 本事务有效列数，支持 1～64 |
| `req_kblocks_total` | 完整矩阵总 K block 数，Q=2、P=4、G=8、V=4 |
| `req_global_kblock` | 当前事务起始全局 K block |
| `req_ntile_base` | 当前事务起始全局 N tile |
| `req_act_data_base` | ACT 数据主存字节基地址 |
| `req_act_scale_base` | ACT scale 主存字节基地址 |
| `req_wgt_base` | 权重 bank 内块地址基值 |
| `req_wgt_bank` | 目标权重 bank，必须为本阶段 inactive bank |
| `req_last` | 当前矩阵最后一个事务 |

配置在事务完成前不得改变。请求接口只表示调度器已预留资源，不代表可以在 MXE 输出到达后临时反压。

### 3.2 FP32 输入

保留 MXE 的 512-bit、16-lane FP32 输出连接方式，并增加明确的全局坐标标签：

```text
fp32_wr_valid
fp32_wr_data[511:0]
fp32_wr_row            全局行/token
fp32_wr_col_base       本拍 16 lane 的全局起始列
fp32_wr_last           当前事务最后一拍
```

流式收集器根据 `row/col_base/lane` 将 FP32 写入 ACT/K block 或 V tile。不得再用 `local_row×4+word16` 作为全矩阵唯一地址。

MXE 没有输出 ready，因此：

- 量化器可以对调度器暴露 `fp32_credit` 或等价可发射信用。
- 调度器必须在**发射 MXE tile 之前**预留 FP32 收集、量化流水线、ACT 主存写和 WGT 写信用。
- 主存或权重下游停顿时，应停止后续 MXE 发射；不能等到 512-bit 输出已经出现后再反压 MXE。
- 首版只承诺在声明的信用范围内工作，不得声称能承受无限 backpressure。

### 3.3 ACT 主存写接口

每个 ACT block 输出：

```text
act_valid_out / act_ready_in
act_data_out[255:0]
act_scale_out[7:0]
act_data_byte_addr
act_scale_byte_addr
act_row_out
act_kblock_out
act_last_out
```

数据和 scale 可由一个打包写通道或两个独立写通道实现，但二者必须作为同一个逻辑 block 提交。若使用两个通道，必须记录 outstanding transaction，只有数据和 scale 都完成后才归还信用；不能出现数据已覆盖而 scale 仍是旧值的可见状态。

### 3.4 WGT 权重缓存写接口

每次只写一个完整 16-lane block：

```text
wgt_valid_out / wgt_ready_in
wgt_data_out[4095:0]
wgt_scale_out[127:0]
wgt_addr_out
wgt_bank_out
wgt_ntile_out
wgt_kblock_out
wgt_last_out
```

打包顺序保持：

```text
ACT data：element e 位于 [e×8 +: 8]
WGT data：lane l / element e 位于 [l×256 + e×8 +: 8]
WGT scale：lane l 位于 [l×8 +: 8]
```

### 3.5 状态与错误

至少提供：

```text
busy、done、error、error_code
fp32_credit、act_write_credit、wgt_write_credit
```

错误至少覆盖：非法坐标、块越界、重复写、未收满即启动、尾块掩码错误、主存地址溢出、WGT 地址越界、目标 bank 与当前计算读 bank 冲突、信用下溢/溢出，以及输出握手期间数据或地址变化。

## 4. ACT 主存布局与全局地址

### 4.1 唯一规范地址

ACT 使用块索引生成主存地址：

```text
global_kblock = src_col_base/32 + local_kblock
block_index   = global_row×K_BLOCKS_TOTAL + global_kblock

data_byte_addr  = act_data_base  + block_index×32
scale_byte_addr = act_scale_base + block_index
```

其中：

- 一个 data block 固定为 32 Byte，一个 scale 固定为 1 Byte。
- `block_index` 是规范逻辑地址；DMA 如何将多个块组成 burst 不得改变其唯一性。
- 禁止只使用 `local_row` 生成地址，禁止所有行组复用同一个局部基地址而不加全局偏移。
- 测试必须独立计算全局地址并检查唯一性，不能直接调用被测 RTL 的地址函数生成期望值。

### 4.2 ACT 尾块与写掩码

无效元素必须在 absmax 前补零；有效块才产生 scale。对于矩阵末尾不足 32 列的 block：

- 仍输出完整 256-bit data 和 8-bit scale，未使用元素位置写零。
- 地址仍按该 block 的全局坐标计算。
- `act_last_out` 只在 `global_kblock==K_BLOCKS_TOTAL-1` 时有效。
- 不允许因尾块只有 3 个有效元素而把它合并到前一个 block。

### 4.3 主存读回约束

联调环境必须实现地址驱动的存储模型：

1. 按 `data_byte_addr/scale_byte_addr` 写入 ACT block。
2. 后续按同一规范地址读回，送入 activation 行 Buffer。
3. 检查一次完整矩阵内所有规范地址只写一次，读取地址均已初始化。
4. 禁止用 `(row,kblock)` 软件字典直接把量化输出塞给 MXE，禁止绕过写地址和读地址。

## 5. 权重缓存写入与 bank 协议

### 5.1 块地址

K/V 均使用：

```text
wgt_addr = wgt_base + global_ntile×K_BLOCKS_TOTAL + global_kblock
```

- K：`K_BLOCKS_TOTAL=2`，`global_kblock` 由 64 维特征决定，只取 0/1。
- V：`K_BLOCKS_TOTAL=4`，`global_kblock=token_base/32`，依次覆盖 0/1/2/3。
- `global_ntile` 按下一次 GEMM 的 16 列输出通道或 16 个 token 分组。
- `wgt_base` 是 bank 内基值，不是主存字节地址。

### 5.2 单端口和乒乓规则

必须遵守现有 `WEIGHT_CACHE_PROTOCOL.md`：

- 一个写拍同时写 16 个 lane 的同一 bank、同一地址。
- 计算读 bank 与外部写 bank 必须不同。
- 同 bank 同拍读写属于非法冲突，即使地址不同也不允许。
- 新权重只预取到 inactive bank，完成后在规定行边界切换 `weight_cache_bank`。
- `weight_cache_rd_base` 只能在行边界改变，行内包括气泡期间保持不变。
- 本任务不为 MXE 内核增加 ready；调度器通过停止后续发射和 drain 保证协议。

### 5.3 K 的逻辑转置与 lane 组装

QKᵀ 使用：

```text
Kᵀ[feature,token] = K[token,feature]
```

K 的每个 token 行按特征 0～31、32～63 量化为两个 block。token 对应 WGT lane：

```text
token 0～15   → ntile 0 的 lane 0～15
token 16～31  → ntile 1 的 lane 0～15
...
token 96～98  → ntile 6 的 lane 0～2
```

收满一个 16-token tile 后，分别输出 `feature_kblock=0、1` 的完整 WGT block。最后 tile 的 lane 3～15 数据和 scale 均补零。K 总共输出 `7×2＝14` 个 WGT block。

### 5.4 V 的 tile 与尾块

V 的 token 是下一次 PV 的 K 维，64 个输出通道分成 4 个 N tile：

1. 固定 16 个输出通道，收集 32 个 token 到 `32×16` FP32 tile。
2. 对每个 lane 沿 32 个 token 求 absmax、scale 并编码。
3. 输出一个完整 `32×16` WGT block。
4. 对 4 个 N tile 和 4 个 token K block 重复。

前三个 token 组分别覆盖 0～31、32～63、64～95；最后一个只有 token 96～98 有效，其余 29 个位置补零。V 总共输出 `4×4＝16` 个 WGT block。

## 6. 各矩阵量化与路由流程

### 6.1 Q：MXE 输出→ACT→主存

Q 为 `99×64`，下一次作为 QKᵀ 的 activation：

```text
X×Wq → MXE FP32 Q
     → 按每行 32 个特征流式量化
     → 每行 kblock=0、1
     → 写 Q 的主存 data/scale 区
     → QKᵀ 前按地址读回 activation 行 Buffer
```

每行 2 个 ACT block，完整 Q 共 198 个 block。行组 32、64、96 必须使用全局行号，不得覆盖前行组。

### 6.2 K：MXE 输出→WGT→权重空闲 bank

```text
X×Wk → MXE FP32 K
     → 每个 token 行流式量化两个特征 block
     → 按 token tile 做 lane 组装和逻辑转置
     → 写权重缓存 inactive bank
     → 完成 14 个 WGT block 后在合法边界切换 bank
```

K 不写 ACT 主存区，也不占用当前 activation 行 Buffer。

### 6.3 P：Softmax FP32→ACT→主存

P 为 `99×99`，下一次作为 PV 的 activation：

```text
FP32 Softmax 输出
  → 按行和 32-token block 流式量化
  → K_BLOCKS_TOTAL=4
  → 写 P 的主存 data/scale 区
  → PV 前按地址读回 activation 行 Buffer
```

每行 kblock 0、1、2 为完整块，kblock 3 只含 token 96～98 的 3 个有效元素，其余 29 个补零。完整 P 共 396 个 ACT block。

### 6.4 V：MXE 输出→2 KiB tile→WGT→权重空闲 bank

```text
X×Wv → MXE FP32 V
     → 收齐 32×16 FP32 tile
     → 沿 token 方向量化 16 个 lane
     → 写权重缓存 inactive bank
     → 完成 16 个 WGT block 后在合法边界切换 bank
```

V 不经过 ACT 主存路径。不得将 V 的 FP32 tile 扩展到旧版 8 KiB，也不得把未收满 tile 的数据提前量化。

### 6.5 其他 ACT 矩阵

| 矩阵 | 来源 | 规模 | 下一次用途 | 总 block 数 |
| --- | --- | --- | ---: | ---: |
| X／X₁／A | 上游 FP32 结果 | 99×64 | FFN/输出投影 activation | 198 |
| G | GELU FP32 输出 | 99×256 | FFN2 activation | 792 |

它们与 Q/P 共用 ACT 主存路径。`global_kblock` 必须覆盖完整列范围：G 为 0～7，不能在 64 列子事务结束后重新从 0 写同一地址。

### 6.6 不进入本量化器的 FP32 结果

QKᵀ 分数 S 后续进入缩放和 Softmax；注意力输出投影 Y、FFN1 输出 H、FFN2 输出 Z 后续进入 bias、残差、GELU 或 LayerNorm。这些结果保持 FP32/高精度，不在进入上述非线性或归一化操作前提前量化。

## 7. 调度、信用与存储资源预留

### 7.1 发射前检查

层调度器每次发射 MXE tile 前必须确认：

1. 对应 FP32 block/tile 收集空间可用。
2. 量化流水线能够接收该 tile 的全部在途输出。
3. ACT 主存写信用足够，或 WGT 输出寄存器和目标 bank 写信用足够。
4. 当前 transaction 的源坐标、目标地址和 bank 已锁存。
5. 目标权重 bank 不与当前计算读 bank 冲突。

若任一条件不满足，停止后续 MXE 发射并等待 drain；不得依赖不存在的 MXE 输出 ready。

### 7.2 ACT/K 双 block 乒乓

建议时序：

```text
block A 收集 FP32 → block A 量化/输出
                    同时 block B 收集后续 FP32
A/B 完成后交换角色
```

若主存或 WGT 输出长期停顿，两块均占满后信用降为 0，调度器停止发射。实现者需给出每级信用计数和最大在途输出数，证明不会发生未收满覆盖、输出覆盖或 scale/data 错位。

### 7.3 V tile 时分复用

首版采用单 2 KiB tile：收满→drain 到量化器→量化并写 WGT→开始下一 tile。双 tile 乒乓属于性能优化，不作为本次功能验收前提。收满后到重新开放收集前，调度器不得发射会写入该 tile 的新 MXE 输出。

### 7.4 activation 行 Buffer 保护

当前 activation 行 Buffer 只有一行且非乒乓，因此：

- Q/P 等动态 activation 不得直接流式写回正在供当前 GEMM 使用的行 Buffer。
- 必须先写主存，在前一 GEMM drain 后，由下一次 GEMM 的行加载阶段读回。
- 只有层调度器确认旧行不再使用时，才允许加载新行。
- 联调必须检查行 Buffer 加载、replay 和 `last_in` 边界，不能只看最终 FP32 数值。

## 8. 分阶段 RTL 与验证环境修改

### 阶段 0：冻结 v2.0 规格和基线

1. 记录当前量化器与 `mxfp8_mxe` 的 Git 提交，建立独立 v2 分支；不回滚现有独立验收修改。
2. 将第 2～7 节转换为接口、地址、信用和 bank 协议检查表。
3. 冻结数值规格不变，记录旧版地址失败为必须关闭的回归项。
4. 明确主存模型、权重缓存和 activation 行 Buffer 的唯一地址来源。

交付：更新后的接口/设计文档、基线提交号、审查记录。

### 阶段 1：替换 FP32 缓存和事务控制

1. 从顶层移除 `quant_fp32_buffer` 及 128 地址写收集控制逻辑。
2. 实现 ACT/K 两个 32 元素 FP32 block 乒乓。
3. 实现 V 单个 `32×16` FP32 tile 和按 token/lane 的写映射。
4. 实现全局坐标标签、尾块掩码和收集完成判断。
5. 实现发射前信用，不在 MXE 输出端增加虚假 ready。

交付：新收集与事务控制 RTL、lint 日志、定向单元测试。

### 阶段 2：重做 ACT/WGT 路由和地址

1. ACT 同时生成 data/scale 主存字节地址。
2. K 使用全局 token tile 和 feature kblock，写完整 16-lane WGT block。
3. V 使用 `token_base/32` 生成全局 kblock，修复旧版全为 0 的问题。
4. 增加 WGT bank 字段和 inactive bank 冲突检查。
5. 增加独立地址断言：范围、唯一性、顺序、last 和握手稳定性。

交付：路由 RTL、地址映射表、协议断言。

### 阶段 3：升级软件黄金模型与测试环境

1. 保留数值黄金模型，删除局部行地址和 V 错误 kblock 生成逻辑。
2. 地址期望由独立的全局坐标参考函数生成；增加与被测生成器不同源的地址唯一性审计。
3. 建立真实稀疏/随机存储模型，ACT 必须写地址后读地址，WGT 必须写 bank/address 后由 MXE 缓存读路径消费。
4. 禁止 V5 使用 `(row,kblock)` 字典或“软件捕获→直接重放”替代物理存储回环。
5. 保存向量、随机种子、日志和 XML。

交付：黄金模型、存储回环 testbench、向量 manifest。

### 阶段 4：完整 QKᵀ 联调

必须实际执行：

```text
X×Wq → Q FP32 → 量化 → 主存写 → 主存读 → activation 行 Buffer ┐
                                                               ├→ MXE QKᵀ FP32
X×Wk → K FP32 → 量化 → 权重 inactive bank → bank 切换 ─────────┘
```

使用完整 99 行规模：Q/K 均为 99×64，QKᵀ 为 99×99。覆盖 198 个 Q ACT block、14 个 K WGT block、7 个 token N tile 和最后 3 个 token。

### 阶段 5：完整 PV 联调

必须实际执行：

```text
Softmax P FP32 → 量化 → 主存写 → 主存读 → activation 行 Buffer ┐
                                                                ├→ MXE PV FP32
X×Wv → V FP32 → 2 KiB tile → 量化 → 权重 bank → bank 切换 ─────┘
```

使用完整 99 行规模：P 为 99×99、V 为 99×64、PV 为 99×64。覆盖 396 个 P ACT block、16 个 V WGT block、末尾 3 token 和 29 个补零位置。

32×16 tile 可用于 bring-up，但不能替代上述两个完整矩阵联调。

### 阶段 6：回归、独立验收和报告

1. 运行 V0～V6，原 MXE 32 项回归保持通过。
2. 数值通路未变时复核并保留 V7 模型精度证据；若任何量化规则变化，必须重跑完整模型精度。
3. 执行者提交自测报告，验收者独立检查源码、原始日志、XML、地址审计和 Git 差异，必要时重跑。
4. 所有阻断问题关闭后才可判定 PASS。

## 9. 完整验证计划

### 9.1 V0：静态审查与 lint

检查：

- 旧 8 KiB `quant_fp32_buffer` 已从新数据通路移除。
- ACT/K 输入缓存总量为 256 Byte，V 为 2 KiB，K/V 使用 WGT 组装寄存器。
- ACT 地址使用 `global_row`，V 使用 `token_base/32`。
- ACT 只写主存，K/V 只写权重 inactive bank。
- 无效元素在 absmax 前补零。
- MXE 数值核心未修改，没有新增不可信的输出反压假设。
- 所有 ready/valid 输出在 stall 时数据、scale、地址和 bank 保持稳定。

通过条件：审查问题全部关闭，Verilator/VCS lint 无新增阻断错误。

### 9.2 V1：数值编码单元

定向覆盖正/负/混合、全零、单元素非零、次正规、最大有限值、饱和边界、absmax 首/中/尾、同指数/跨指数、NaN/Inf，以及至少 1,000 组固定种子随机 32 元素 block。

逐位比较 E4M3 字节、E8M0 scale 和状态标志。通过条件：0 失配，并确认与现有数值规格一致。

### 9.3 V2：流式缓存、地址与信用

至少覆盖：

- ACT/K 两个 block 乒乓连续收集和量化，验证无覆盖、无旧数据污染。
- V tile 全部 `32×16` 坐标，验证 token、lane 和字节顺序。
- `valid_rows=1、3、31、32`，`valid_cols=1、3、35、63、64`。
- 主存 data/scale 地址一一对应，完整矩阵内无重复写。
- WGT 地址、bank、ntile、kblock 和 last 全部正确。
- 随机主存/WGT ready 停顿，信用耗尽时调度器停止发射。
- 同 bank 读写冲突能被调度约束避免或被断言捕获。
- 连续事务不清存储，旧数据不得影响 absmax 或输出。

通过条件：数据、scale、地址、事务计数和信用曲线全部符合参考模型。

### 9.4 V3：矩阵定向验证

| 测试 | 必查内容 | 通过条件 |
| --- | --- | --- |
| Q | 99 行、2 block/行、最后 3 行、主存全局地址 | 198 ACT 逐位一致，0 重复地址 |
| K | 逻辑转置、7 N tile、最后 3 lane、inactive bank | 14 WGT 逐位一致 |
| V | 32 token 归约、4 N tile、4 K block、末尾 29 个零 | 16 WGT 逐位一致 |
| P | 99 列、4 block/行、尾 block 3 元素 | 396 ACT 逐位一致，0 重复地址 |
| X／X₁／A | 通用 99×64 ACT 地址复用 | 每类 198 ACT 逐位一致 |
| G | 99×256、8 block/行、4 个列区域 | 792 ACT 逐位一致，0 重复地址 |

每类矩阵至少运行确定性定向、固定种子随机、尾部/信用压力三组测试。地址期望和唯一性检查必须独立于被测地址生成器。

### 9.5 V4：连续事务、主存和 bank 压力

- 连续执行 Q→K→V→P→G，不清空 SRAM/主存模型。
- 重复同一矩阵但更换数据，确认相同地址被完整更新，无 scale/data 混代。
- 随机插入主存写响应和 WGT 写 ready 停顿，验证有限信用下不丢数、不重复、不乱序。
- 验证权重写 bank 始终不同于当前计算读 bank。
- 验证 bank 只在合法边界切换，行内 `weight_cache_rd_base` 保持稳定。
- 验证 busy/done、outstanding 写和信用归还一致。

### 9.6 V5：完整 MXE 存储回环联调

QKᵀ 和 PV 必须分别满足：

1. 量化器输出按真实地址写主存或权重 bank。
2. MXE 输入来自主存读回或权重缓存读，不是软件字典直送。
3. 覆盖完整 99 行、所有 N tile、尾块和 bank 切换。
4. 量化数据、scale、地址与独立黄金模型逐位一致。
5. MXE 每个 FP32 输出与启用相同动态量化规则的位精确软件模型逐位一致。
6. 检查输出 valid 对齐、行尾、输入行 reuse 和事务总数。

可保留一个 32×16 bring-up 用例帮助定位，但报告必须单列完整矩阵结果，不能用 bring-up 代替。

### 9.7 V6：原 MXE 回归

重新运行并确认：

- 原 MXE 9/9。
- 基线/修改版等价 5/5。
- `K_MAX=256、N_MAX=64` 权重缓存 9/9。
- `K_MAX=160、N_MAX=48` 权重缓存 9/9。

通过条件：32/32，0 failure、0 error。若修改了 MXE full 层或权重缓存接口，还需审查修改 diff 并补充协议回归。

### 9.8 V7：模型级动态量化精度

记录浮点 Top-1、动态量化 Top-1、下降百分点、样本数和样本划分哈希。研究生组通过门限为相对浮点基线下降不超过 2 个百分点。

- 若 v2.0 仅改变缓存和路由且数值逐位不变，可复核并引用已有位精确全模型结果，但必须说明本次复用的证据路径。
- 若数值规则、尾块有效数据或模型计算结果发生变化，必须重跑约定评测集。
- 前端联调失败时，即使旧模型精度结果通过，也不能据此判定 v2.0 验收通过。

## 10. 验收闸门

只有同时满足以下条件，才能标记“v2.0 流式量化器及指定 MXE 联调前端验证完成”：

- V0～V6 全部执行，0 failure、0 error。
- 不再使用旧 8 KiB 共享 FP32 Buffer；ACT/K/V 缓存规模符合第 2 节。
- Q/K/V/P/X/X₁/A/G 的数据、scale、block 数量、全局地址和路由目标全部正确。
- ACT 全局地址失配为 0，非预期重复地址为 0；V 的 token kblock 覆盖 0/1/2/3。
- Q/P 真实经过主存写/读和 activation 行 Buffer；K/V 真实经过权重 inactive bank 和 bank 切换。
- 完整 99 行 QKᵀ、PV 的 MXE FP32 输出与位精确软件模型逐位一致。
- 随机下游停顿和信用耗尽不会造成数据覆盖、丢失、重复或 bank 冲突。
- 原 MXE 32 项回归保持通过。
- 原始日志、XML、随机种子、Git 提交和报告路径可追溯。
- 独立验收者关闭旧版 1,084 个地址失配/重复地址问题及真实回环覆盖缺口。

“完整 KWT-1 动态量化精度通过”还必须满足 V7；未执行或未有效复核 V7 时，只能声明指定前端单元与联调通过。

## 11. 必须输出的验收报告

报告保存为：

```text
fp32_mxfp8_quantizer/FP32_TO_MXFP8_STREAM_QUANTIZER_ACCEPTANCE.md
```

报告至少包含：

1. **任务信息**：日期、执行者、验收者、分支、RTL/测试提交和 MXE 基线提交。
2. **实现摘要**：256 Byte ACT/K 缓存、2 KiB V tile、WGT 组装、主存与权重路由。
3. **资源对照**：v1.0 8 KiB Buffer 删除情况，以及 v2.0 各数据存储容量。
4. **接口与地址核查**：FP32 输入坐标、ACT data/scale 地址、WGT bank/address 和尾块规则。
5. **信用与调度证据**：最大在途输出、信用耗尽、下游停顿、无 MXE 输出反压的调度证明。
6. **V0～V7 结果表**：每项测试数、通过数、失败数、错误数、日志和结论。
7. **矩阵覆盖表**：每种矩阵实际 ACT/WGT block 数、地址失配数、重复地址数。
8. **完整 QKᵀ 联调**：99×64 Q/K、99×99 输出、198 ACT、14 WGT、bank 切换及 FP32 逐位比较。
9. **完整 PV 联调**：99×99 P、99×64 V、99×64 输出、396 ACT、16 WGT、尾块及 FP32 逐位比较。
10. **原 MXE 回归**：32 项测试是否保持通过。
11. **模型精度**：V7 结果或有效证据复核；未完成时明确标记。
12. **问题与修复**：所有失配、根因、修改提交和修复后重跑结果，尤其旧版地址问题。
13. **证据路径**：本地/服务器工程、原始日志、XML、向量、manifest 和审计脚本。
14. **最终结论与边界**：区分量化器、指定 MXE 联调、完整模型精度和未运行的 DC/PPA。

报告结论只能使用：

```text
PASS：V0～V7 全部通过，指定完整联调和模型精度均通过
PASS_FRONTEND_ONLY：V0～V6 通过，但 V7 未完成或仅保留有效历史证据
FAIL：存在未关闭失配、地址/协议错误、覆盖缺口或回归失败
```

若引用历史 V7 证据，报告必须明确写“历史精度证据复核”，不能伪装成本次重新运行。

## 12. 最终交付清单

- v2.0 流式量化、重排和路由 RTL。
- ACT/K 双 block 乒乓、V 2 KiB tile 和 WGT 组装逻辑。
- ACT 主存写/读与权重 bank 写/读联调环境。
- 独立软件黄金模型、地址审计和向量生成器。
- Q/K/V/P/G/X/X₁/A 单元与矩阵测试。
- 完整 99 行 QKᵀ 和 PV 的真实存储回环仿真。
- 原始日志、XML、随机种子和 manifest。
- 原 MXE 32 项回归结果。
- 动态量化模型精度结果或历史证据复核说明。
- `fp32_mxfp8_quantizer/FP32_TO_MXFP8_STREAM_QUANTIZER_ACCEPTANCE.md`。
- 可追溯的 Git 提交；不擅自回滚已有独立验收文件和审计证据。
