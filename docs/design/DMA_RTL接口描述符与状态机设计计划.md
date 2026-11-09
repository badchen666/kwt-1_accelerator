# DMA RTL 接口、描述符位域与状态机设计计划

> 状态：R0～R8 已实现并验收通过；后续为并行调度优化与 PPA 评估  
> 适用对象：KWT-1 MXFP8 加速器、E203、512 KiB 多 Bank 共享 SRAM、四核 MXE 及独立块量化器

## 1. 设计目标与边界

### 1.1 目标

设计一套可接入现有系统的 DMA RTL，使其完成：

1. 从共享 SRAM 读取描述符并顺序执行描述符链。
2. 从共享 SRAM 向 Activation／Weight 复用乒乓 Buffer 装载数据。
3. 为 FP32→MXFP8 量化器提供流水化读取和写回通路。
4. 提供通用共享 SRAM 读、写数据通路，供后续 MXE 输出写回等模块使用。
5. 与 E203 配合：描述符由普通存储指令写入共享 SRAM，NICE 仅发送启动门铃和查询状态，不承载矩阵数据。
6. 最终替换 `attention_dataflow_model` 中的软件 DMA，复跑真实 MXE／SRAM／量化器 RTL 在环的单层 Attention 仿真。

### 1.2 已确定的架构决策

| 项目 | 决策 |
|---|---|
| 物理通道 | 单物理 DMA 通道，不为不同数据类型复制完整 DMA |
| 读写关系 | 独立的 32 B/cycle 读流水线和 32 B/cycle 写流水线 |
| 读仲裁 | 每拍最多一个 32 B 读授权；描述符、Weight、Activation、通用读和量化读取统一仲裁 |
| 量化 outstanding | 最多 2 个块级 outstanding；每块 128 B FP32，即 4 个 32 B Beat |
| 描述符队列 | 2 项命令／描述符等待队列；等待队列按命令优先级选择，描述符链内顺序执行、顺序完成 |
| 描述符位置 | 放在共享 SRAM，由 DMA 通过自己的 SRAM 主端口读取 |
| 描述符大小 | 固定 32 B，一次逻辑读完成取指 |
| 数据组织 | 支持连续和二维 stride；支持固定顺序描述符链，不做通用链表式 Scatter/Gather 引擎 |
| E203 接口 | 普通 store 写描述符；NICE 发送轻量 doorbell；NICE 请求不等待整个 DMA 搬运完成 |
| 复用 Buffer | 软件管理，无 tag、替换和 cache 一致性逻辑 |
| 首版不对标 | 不实现多物理通道、任意非对齐跨步、通用 S/G、虚拟地址和硬件 cache 一致性 |

“单物理通道”指只有一套共享 SRAM 读写端口和一套地址生成／响应路由硬件。为保留当前数据流中的量化与权重预取重叠，允许一个后台 QUANT 数据流与一个前台 FILL／GENERIC 数据流同时挂起，但不复制物理读写通道，完成事件仍按描述符顺序上报。

## 2. 现有硬件接口约束

### 2.1 共享 SRAM

现有实现：`shared_sram_512kbyte/rtl/shared_sram_512kbyte.v`

- 总容量 512 KiB，4 Bank，每 Bank 8192×128 bit。
- 两个 16 B 读通道和两个 16 B 写通道。
- 合计 32 B/cycle 读＋32 B/cycle 写。
- 地址为 15 bit、以 16 B entry 为单位；连续两个 entry 组成一次 32 B 访问。
- 同步一拍读；同方向同 Bank 时 channel 0 优先；read-first。
- 每个写通道有独立 16 bit 字节写使能。

DMA 对内部模块呈现 32 B 逻辑接口，由 `dma_sram_adapter` 转成两个 16 B 物理通道。首版 32 B 请求必须 32 B 对齐，因此两个 16 B 地址天然落在不同 Bank，不应因同 Bank 冲突损失带宽。

### 2.2 MXE 复用 Buffer

现有实现：`mxfp8_4mxe_k128_n128/rtl/mxfp8_4mxe_top.v`

| 项目 | Activation Buffer | Weight Buffer |
|---|---:|---:|
| 每 bank entry 数 | 128 | 128 |
| 每 entry 数据 | 1024 bit | 1024 bit |
| 每 entry scale | 32 bit | 32 bit |
| 每 entry 总宽度 | 1056 bit | 1056 bit |
| 每 entry 逻辑内容 | 4 个 Activation MXFP8 block | 4 个 Weight MXFP8 block |
| 填充信号 | bank、7 bit entry 地址、数据、scale、wr_en | 同左 |

每个 MXFP8 block 含 32 B code＋1 B scale；4 个 block 组成一个 132 B 逻辑 entry。实际 Buffer 接口没有 ready，DMA／调度器必须保证只写非活跃 bank，且写 entry 时不会与计算侧所有权冲突。

### 2.3 独立块量化器

现有实现：`fp32_mxfp8_block_quantizer/rtl/fp32_mxfp8_block_quantizer.v`

- 请求含 `req_src_addr`、`req_dst_data_addr`、`req_dst_scale_addr`、`req_valid_len`、`req_block_id` 和 `req_last`。
- 每个请求读取 128 B FP32，即 4 个 32 B Beat。
- 响应使用 `rd_resp_buffer` 区分两个内部 Buffer，`rd_resp_last` 标识第 4 个 Beat。
- 数据和 scale 使用独立写通道，允许任意顺序完成。
- 内部最多两个块 outstanding，完成保持请求顺序。

### 2.4 E203 NICE

NICE 适配层必须保持请求信息直到 `nice_req_valid && nice_req_ready`，响应同样遵守 valid／ready 握手。具体 custom opcode 与 NICE 指令字段映射在适配层完成，本计划不虚构 opcode。

软件顺序要求：

1. E203 用普通存储指令写一个或多个 32 B 描述符。
2. 执行必要的存储排序／fence，确保描述符对共享 SRAM 可见。
3. 通过 NICE 发出 doorbell。
4. NICE 在命令被 DMA 接收后快速响应，而不是等待所有数据搬运结束。
5. 通过中断或短 NICE 状态查询获取完成／错误状态。

## 3. 模块划分与数据通路

```text
E203 普通 store ───────────────► 共享 SRAM 中的描述符
E203 NICE ─► e203_nice_dma_adapter ─► 2 项命令队列 ─► dma_core
                                                       │
                         ┌─────────────────────────────┼──────────────────────────┐
                         │                             │                          │
                         ▼                             ▼                          ▼
                  描述符地址生成                 读地址生成                   写地址生成
                         │                             │                          │
                         └────────────► dma_read_arbiter ◄── quantizer rd_req     │
                                                       │                          │
                                                       ▼                          ▼
                                              dma_sram_adapter ◄────────── dma_write_arbiter
                                                       │                          │
                                                       ▼                          ▼
                                                共享 SRAM 读端口             共享 SRAM 写端口
                                                       │
                                                       ▼
                                               响应路由／credit
                                      ┌────────────┼─────────────┬──────────────┐
                                      ▼            ▼             ▼              ▼
                                  描述符       Weight适配    Activation适配   量化器／通用读
                                                   │             │
                                                   ▼             ▼
                                             Weight Buffer  Activation Buffer
```

### 3.1 模块职责

| 模块 | 职责 |
|---|---|
| `dma_core` | 轻量顶层封装，保持核心外部接口并连接下列五个内部模块 |
| `dma_task_cfg_regs` | 2 项命令队列、优先级选择、当前任务配置寄存器、描述符链控制、完成／错误／abort |
| `dma_desc_parser` | 描述符读取、8 个 Word 锁存、R1 合法性检查和描述符响应排空 |
| `dma_online_pipeline` | GENERIC 连续／二维地址生成、读响应 FIFO／credit、写 Beat 检查和传输排空 |
| `dma_r_itf` | 描述符读与 Generic 读的请求／响应边界连接 |
| `dma_w_itf` | Generic 写请求边界、输入流握手和 Beat 完成反馈 |
| `dma_read_arbiter` | 统一读授权、优先级、有界高优先级 burst、响应 tag |
| `dma_write_arbiter` | 通用写、量化数据和 scale 写仲裁，每拍最多一个逻辑 32 B 写 |
| `dma_sram_adapter` | 32 B 逻辑访问与两个 16 B SRAM 通道之间转换，地址越界检查 |
| `dma_weight_adapter` | 收集 4 个 MXFP8 block，重组为 1024 bit data＋32 bit scale 的 Buffer entry |
| `dma_activation_adapter` | 收集 4 个 MXFP8 block，重组为 1024 bit data＋32 bit scale 的 Buffer entry |
| `e203_nice_dma_adapter` | NICE 请求与内部 `cmd_*`／状态接口之间转换，隔离 opcode 细节 |

通用 DMA 核心只处理地址、长度、stride 和 Beat；33 B block 到 1056 bit entry 的格式理解放在 client adapter 中，避免把 MXE 数据组织扩散到所有 DMA 通路。

## 4. DMA 顶层逻辑接口

以下信号是内部产品接口定义，不要求原样暴露到芯片引脚。位宽未特别说明时均为 1 bit。

### 4.1 时钟、命令与状态

| 信号 | 方向（相对 DMA） | 位宽 | 说明 |
|---|---|---:|---|
| `clk`、`rst_n` | 输入 | 1 | 同步时钟、低有效复位 |
| `cmd_valid`、`cmd_ready` | 输入／输出 | 1 | 内部命令握手；队列有空间时 ready |
| `cmd_desc_addr` | 输入 | 32 | 首描述符共享 SRAM 字节地址，32 B 对齐 |
| `cmd_priority` | 输入 | 2 | 命令在等待队列中的调度优先级 |
| `cmd_abort` | 输入 | 1 | 为 1 时表示 abort 命令，忽略描述符地址 |
| `busy` | 输出 | 1 | 当前链、后台量化、响应或写回尚未完全排空 |
| `done_valid` | 输出 | 1 | 完成脉冲，按描述符请求顺序产生 |
| `done_desc_id` | 输出 | 16 | 完成描述符的 `DESC_ID` |
| `done_chain` | 输出 | 1 | 当前完成的是链尾描述符 |
| `error_valid` | 输出 | 1 | 错误事件单周期脉冲；适配器另行锁存为待处理状态 |
| `error_code` | 输出 | 8 | 错误码 |
| `error_desc_id` | 输出 | 16 | 出错描述符 ID |
| `error_addr` | 输出 | 32 | 出错描述符或数据地址 |
| `completed_desc_id` | 输出 | 16 | 最近顺序完成的描述符 ID |

`cmd_priority` 只决定等待队列中的启动顺序；描述符内的 `PRI` 决定执行期间的数据读优先级。abort 不伪造正常完成事件，而是以专用状态上报。

### 4.2 共享 SRAM 逻辑读接口

| 信号 | 方向 | 位宽 | 说明 |
|---|---|---:|---|
| `mem_rd_req_valid`、`mem_rd_req_ready` | 输出／输入 | 1 | 逻辑 32 B 请求握手 |
| `mem_rd_req_addr` | 输出 | 32 | 共享 SRAM 字节地址，32 B 对齐 |
| `mem_rd_req_tag` | 输出 | 8 | 包含 client、buffer、last 等路由信息 |
| `mem_rd_resp_valid` | 输入 | 1 | adapter 返回的一拍后响应 |
| `mem_rd_resp_data` | 输入 | 256 | 32 B 数据 |
| `mem_rd_resp_tag` | 输入 | 8 | 原样返回的请求 tag |

SRAM 已返回的数据不能反压，因此该响应口故意不设置 `mem_rd_resp_ready`。DMA 必须在授权前取得响应 FIFO credit，保证所有已授权响应都有确定接收位置。

### 4.3 共享 SRAM 逻辑写接口

| 信号 | 方向 | 位宽 | 说明 |
|---|---|---:|---|
| `mem_wr_req_valid`、`mem_wr_req_ready` | 输出／输入 | 1 | 逻辑写握手 |
| `mem_wr_req_addr` | 输出 | 32 | 32 B 对齐的共享 SRAM 字节地址 |
| `mem_wr_req_data` | 输出 | 256 | 写数据 |
| `mem_wr_req_strb` | 输出 | 32 | 字节写使能，支持末 Beat 部分有效 |
| `mem_wr_req_last` | 输出 | 1 | 当前描述符或行的最后一个 Beat |

写握手即表示 SRAM 已接受该写；首版不额外增加写响应通道。

### 4.4 量化器接口

优先直接复用现有信号，不重新包装一套不兼容协议：

- 请求：`req_valid/ready`、`req_src_addr`、`req_dst_data_addr`、`req_dst_scale_addr`、`req_valid_len[5:0]`、`req_block_id[7:0]`、`req_last`。
- 读请求：`rd_req_valid/ready`、`rd_req_addr[31:0]`、`rd_req_buffer`。
- 读响应：`rd_resp_valid/ready`、`rd_resp_data[255:0]`、`rd_resp_buffer`、`rd_resp_last`。
- 写回：`data_wr_valid/ready/addr/data` 与 `scale_wr_valid/ready/addr/data`。
- 状态：`busy`、`done_valid`、`done_block_id`、`done_last`、`error`、`error_code`、`outstanding`。

DMA 的读仲裁器把量化器 `rd_req_*` 当作一个 client；响应路由恢复 `buffer` 和 `last`。写仲裁器必须分别接收 data 和 scale，不能假定二者同拍出现。

### 4.5 复用 Buffer 填充接口

| 信号组 | 数据位宽 | scale 位宽 | 其余字段 |
|---|---:|---:|---|
| `weight_fill_*` | 1024 | 32 | valid／ready、bank、entry[6:0]、last |
| `activation_fill_*` | 1024 | 32 | valid／ready、bank、entry[6:0]、last |

adapter 每收齐 4 个 `{32 B code, 1 B scale}` 才产生一次 entry 写。最后一个 entry 不足 4 个 block 时，缺失 lane／row 的 code 和 scale 必须填 0，并保留真实 block 的顺序。

### 4.6 通用流接口

- 通用读输出：`gen_rd_valid/ready`、`gen_rd_data[255:0]`、`gen_rd_keep[31:0]`、`gen_rd_last`。
- 通用写输入：`gen_wr_valid/ready`、`gen_wr_data[255:0]`、`gen_wr_strb[31:0]`、`gen_wr_last`。

通用写描述符负责生成目标地址，client 只提供数据流。MXE FP32 输出写回可在后续通过该接口接入，不在本次计划中修改 MXE。

## 5. 32 B 描述符格式

每个描述符为 8×32 bit，共 32 B；多字节字段采用小端字节序。所有保留位必须写 0。

### 5.1 字字段定义

| Word | 名称 | 定义 |
|---|---|---|
| W0 | `SRC_BASE` | 源共享 SRAM 字节地址；通用写描述符保留为 0 |
| W1 | `DST_BASE` | 目标共享 SRAM 字节地址，或复用 Buffer 逻辑地址 |
| W2 | `ROW_LEN`／`ROW_COUNT` | `[15:0]` 每行字节数；`[31:16]` 行数 |
| W3 | `SRC_ROW_STRIDE` | 源相邻行起点字节距离；通用读为 0 时等于 `ROW_LEN` |
| W4 | `DST_ROW_STRIDE` | 目标相邻行起点字节距离；通用写为 0 时等于 `ROW_LEN` |
| W5 | `CTRL` | 类型、方向、优先级、链控制及描述符 ID，见下表 |
| W6 | `NEXT_DESC_ADDR` | 下一描述符字节地址；`LAST=1` 时必须为 0 |
| W7 | `RESERVED` | 保留，必须为 0 |

### 5.2 W5 `CTRL` 位域

| 位 | 名称 | 定义 |
|---|---|---|
| `[2:0]` | `KIND` | 0：GENERIC；1：WEIGHT_FILL；2：ACTIVATION_FILL；3：QUANT；4～7 非法 |
| `[3]` | `DIR` | 0：读／产生型；1：写／消费型。仅 GENERIC 允许取 1 |
| `[4]` | `IRQ_EN` | 描述符顺序完成后请求中断 |
| `[5]` | `LAST` | 1 表示描述符链尾 |
| `[6]` | `VALID` | 必须为 1，否则按非法描述符处理 |
| `[8:7]` | `PRI` | 数据读优先级，0 最低、3 最高 |
| `[15:9]` | `RESERVED` | 必须为 0 |
| `[31:16]` | `DESC_ID` | 软件定义的描述符标识，用于完成和错误定位 |

描述符链只用于固定顺序任务衔接，不等同于允许任意地址段的通用 Scatter/Gather。建议参数 `MAX_DESC_PER_CHAIN=16`，防止链环或损坏指针导致永久运行；同时检测直接自环 `NEXT_DESC_ADDR==当前描述符地址`。

### 5.3 各类描述符的字段解释

| KIND | DIR | 数据流 | 特殊约束 |
|---|---:|---|---|
| GENERIC | 0 | SRAM→通用读 client | `SRC_BASE` 和源行起点 32 B 对齐；`DST_BASE/W4=0`；末 Beat 用 `keep` 表示有效字节 |
| GENERIC | 1 | 通用写 client→SRAM | `SRC_BASE/W3=0`；`DST_BASE` 和目标行起点 32 B 对齐；末 Beat 用 `strb` |
| WEIGHT_FILL | 0 | SRAM→Weight adapter | `DST_BASE` 是 Buffer 逻辑地址；`W4=0` |
| ACTIVATION_FILL | 0 | SRAM→Activation adapter | `DST_BASE` 是 Buffer 逻辑地址；`W4=0` |
| QUANT | 0 | SRAM→量化器→SRAM | 首版仅支持原位量化：`DST_BASE==SRC_BASE`，`W4=0` |

复用 Buffer 逻辑地址编码：`DST_BASE[7]` 为目的 bank，`DST_BASE[6:0]` 为起始 entry，`DST_BASE[31:8]` 必须为 0。entry 地址随每 4 个源 block 自动加 1，达到 128 或跨 bank 时按地址越界处理，不自动翻转到另一 bank。

### 5.4 MXFP8 源块与量化布局约定

为与当前软件参考模型保持一致，首版采用现有原位布局：

```text
block_base = SRC_BASE + block_index * SRC_ROW_STRIDE
code       = block_base[0:31]       // 32 B MXFP8 code
scale      = block_base[64]         // 1 B E8M0 scale
```

- WEIGHT_FILL／ACTIVATION_FILL：`ROW_LEN=128`，`ROW_COUNT=MXFP8 block 数`，`SRC_ROW_STRIDE` 必须为 32 B 的整数倍且不小于 128，通常取 128；这里不允许用 0 表示默认 stride。
- QUANT 的 `SRC_ROW_STRIDE` 遵循相同规则；如果最后一个块的 `ROW_LEN` 不同，应使用单独描述符表达。
- client adapter 只提取 code 和 scale，不把保留字节写入复用 Buffer。
- scale 读仍通过统一 32 B 读端口完成，只消费目标字节；性能统计需分别记录“授权 Beat／总线占用”和“有效载荷字节”，不能把二者混为一谈。
- QUANT：`ROW_LEN` 为每块有效 FP32 字节数，必须是 4 的倍数且范围为 4～128；`req_valid_len=ROW_LEN/4`。
- QUANT 的第 i 个请求：`req_src_addr=block_base`、`req_dst_data_addr=block_base`、`req_dst_scale_addr=block_base+64`。
- `req_block_id` 使用块序号低 8 位；DMA 内部另保留更宽的块计数，用于完成和错误检查。

这一约定是有意的首版限制，不代表 MXFP8 只能采用该存储格式。后续若要改成紧凑 33 B block 或独立 scale 数组，应扩展描述符格式和 adapter，而不是在 RTL 中隐式猜测。

### 5.5 对齐、长度与越界规则

1. 描述符地址、所有实际发起的 32 B 读写地址必须 32 B 对齐。
2. 首版二维描述符要求每个行起点对齐，因此连续／二维模式的基址和 stride 均须为 32 B 的整数倍。
3. `ROW_LEN` 和 `ROW_COUNT` 不得为 0；通用末 Beat 可只有部分字节有效。
4. WEIGHT_FILL／ACTIVATION_FILL／QUANT 使用固定块格式，不支持任意非对齐行起点。
5. 地址检查采用 `SRAM_BASE ≤ address` 且 `address+access_size ≤ SRAM_BASE+512 KiB`，计算时使用更宽中间结果，避免 32 bit 加法回绕。
6. stride 不得造成未声明的行重叠、地址回绕或越界；Buffer entry 不得越过当前 bank。
7. 非法 `KIND/DIR`、保留位非 0、`LAST=1` 但 NEXT 非 0、链环或描述符数超限均报错。

## 6. 读仲裁、outstanding 与响应路由

### 6.1 每拍授权规则

默认优先级：

1. 描述符读取，仅占一个 Beat。
2. 非量化数据 client，先比较 `PRI`，同级按 Weight→Activation→Generic 决胜。
3. 量化器读取。

高优先级连续 burst 必须有界，建议每连续授权 32 个 Beat 后，若量化器已等待则至少给量化器一次授权机会。描述符取指是单 Beat，不受该计数限制。该策略避免 Wv 等长预取长期饿死量化读取，同时保留权重预取优先级。

### 6.2 tag 与响应路由

每个读授权在当拍记录：

- client 类型；
- 描述符 ID／本地块序号；
- 量化器 buffer；
- 当前 Beat 是否 `last`；
- 目的行列或 entry 信息；
- 有效字节数。

SRAM adapter 将 tag 与一拍后数据一起返回。响应路由只依据 tag，不依赖“当前正在执行哪个描述符”，因此允许描述符读取、后台量化与前台填充存在交叠。

### 6.3 credit 与 backpressure

- 授权前检查目标 client 的响应 FIFO credit，无 credit 不得授权。
- FIFO 最小深度按“已授权但尚未被 client 接收”的最大 Beat 数推导；一拍 SRAM 下至少保留必要的 skid 项，而不是假设 client 永远 ready。
- 量化器每个已接受块固定需要 4 个响应 Beat，两个内部 buffer 分别计数，不得交叉覆盖。
- FIFO 溢出、无请求 tag 的响应、提前／缺失 last 都属于协议错误，必须停止新请求并上报。
- 普通 SRAM 读地址生成可连续发射，不允许退化成“发一个 Beat、等一个响应、再发下一个 Beat”。

### 6.4 两级 outstanding 的含义

“双 outstanding”首版特指量化器的两个 128 B 块级事务：

1. 量化器最多接受两个块请求。
2. 每块的 4 个读 Beat 连续或按仲裁间隙发射。
3. 响应可按 buffer 交错，但同一块内保持 Beat 顺序。
4. 量化完成和 DMA 描述符完成仍保持请求顺序。

通用／Buffer 填充读的 Beat outstanding 由响应 FIFO credit 单独约束，不能误写成整个 DMA 永远只允许两个 32 B 请求。

## 7. 状态机设计

### 7.1 主描述符状态机

```text
                 ┌────────────────────────────────────────────┐
                 │                                            │
                 ▼                                            │
IDLE → DESC_FETCH → DESC_CHECK → ROW_SETUP → XFER → DESC_DRAIN │
                 │          │                    │             │
                 │          └────非法────────────┤             │
                 │                               ▼             │
                 │                           DESC_DONE → NEXT_CHECK
                 │                               │             │
                 │                    LAST=1 ────┘             │
                 │                    LAST=0 → DESC_FETCH ─────┘
                 │
                 └──────────────► ERROR／ABORT_DRAIN → IDLE
```

| 状态 | 主要动作 | 退出条件 |
|---|---|---|
| `IDLE` | 等待命令队列；清除上一链临时状态 | 收到有效 doorbell |
| `DESC_FETCH` | 通过统一读端口读取一个 32 B 描述符 | 描述符响应完整返回 |
| `DESC_CHECK` | 检查 VALID、保留位、类型、对齐、范围、链深度 | 合法则建立执行上下文；否则进入错误 |
| `ROW_SETUP` | 初始化当前行地址、行计数、Beat 计数和 client 状态 | 地址生成器可启动 |
| `XFER` | 发出读／写／量化请求；地址生成器独立连续运行 | 所有请求已发出，不再产生新地址 |
| `DESC_DRAIN` | 等待读响应、client FIFO、量化写回和 SRAM 写握手全部完成 | 当前描述符无未决事务 |
| `DESC_DONE` | 顺序上报完成，按 `IRQ_EN` 请求中断 | 完成事件被状态逻辑接收 |
| `NEXT_CHECK` | 根据 LAST 和 NEXT 决定结束或继续 | 回 IDLE 或取下一条描述符 |
| `ERROR` | 锁存错误码、地址、DESC_ID，停止新授权 | 转入排空 |
| `ABORT_DRAIN` | 停止新请求，排空已经授权的读响应和写操作 | 无在途事务后回 IDLE |

上图描述单个描述符上下文的生命周期，不表示整个 DMA 永远只能存在一个上下文。链级调度器额外遵守以下规则：

1. 任意时刻最多保留一个后台 QUANT 上下文和一个前台 FILL／GENERIC 上下文。
2. 当前 QUANT 的全部块请求已经提交、进入 `DESC_DRAIN` 后，链级调度器可以取并启动下一条非 QUANT 描述符，实现量化与权重预取交叠。
3. 下一条仍为 QUANT，或前台 client／响应路由资源不足时，不得提前启动。
4. 后启动的描述符可以先完成数据搬运，但完成控制器必须暂存其完成事件，等待前序描述符完成后再按链内顺序上报。
5. 非 QUANT 描述符之间首版只允许预取下一条描述符，不允许两个前台数据流并行，以限制地址生成和 FIFO 面积。

因此，主 FSM、后台量化上下文和顺序完成控制器是三个协作部分；不能仅用一条串行 FSM 同时承担全部并行与排序功能。

### 7.2 读地址生成器

读地址生成不随主 FSM 每个 Beat 往返切换，而是由独立计数器运行：

- 通用读：`row_addr → beat_addr → 下一 Beat → 下一行`。
- Weight／Activation：每个源 block 生成 code 读和 scale 读，再把逻辑块送入对应 adapter。
- QUANT：主控只提交块请求；具体 4 Beat 地址由量化器现有 `rd_req_addr` 给出，DMA 不重复生成。
- 每次发射都同时检查响应 credit 和 outstanding 限制。

### 7.3 写通路与完成检测

- 通用写：地址生成与 `gen_wr_*` 数据流握手同步，只有数据和地址同时有效才向 SRAM 发请求。
- 量化写：data 和 scale 分别握手；二者都完成后才计入该量化块写回完成。
- 描述符完成条件不是“最后一个读请求已发出”，而是所有读响应已消费、所有 client 缓冲已清空、所有写已被 SRAM 接受。
- 后台量化未完成时，即使下一条描述符已可准备，也不得越过前序描述符产生完成事件。

### 7.4 abort 与错误恢复

1. abort／错误首先关闭新描述符取指和新数据授权。
2. 已授权 SRAM 读仍会返回，必须继续接收并写入响应 FIFO 或安全丢弃到专用 drain 计数路径。
3. 已经接受的 SRAM 写不能撤回；状态报告必须标明 abort／错误，不能让软件误以为完整链成功。
4. 在途计数归零、量化器回到安全状态后释放 bank／client 所有权，再回 IDLE。
5. 首版不要求从任意错误点无损续传；软件重新初始化描述符链和复用 Buffer 所有权。

## 8. 错误码与可观测性

建议首版错误码：

| 值 | 名称 | 含义 |
|---:|---|---|
| `0x00` | NONE | 无错误 |
| `0x01` | DESC_ADDR | 描述符地址未对齐、越界或读取失败 |
| `0x02` | DESC_FIELD | 长度／行数为 0、保留位非 0、非法 LAST/NEXT |
| `0x03` | UNSUPPORTED | 非法 KIND／DIR 或首版不支持的组合 |
| `0x04` | ALIGN | 数据地址或 stride 对齐错误 |
| `0x05` | RANGE | 数据、scale 或 Buffer entry 越界／回绕 |
| `0x06` | RESP_PROTOCOL | 无 tag 响应、last 错误、响应顺序错误 |
| `0x07` | FIFO_OVERFLOW | 响应或写 FIFO 溢出，正常设计下必须不可达 |
| `0x08` | ABORTED | 软件 abort，非硬件故障 |
| `0x09` | BUFFER_OWNERSHIP | 试图写入当前活跃复用 Buffer bank；R3 已采用 |
| `0x0A` | CHAIN_LIMIT | 描述符链超限或检测到链环 |
| `0x0B` | QUANT_ERROR | 量化器错误，保留原量化器错误码到扩展状态寄存器 |
| `0x0C` | TIMEOUT | 等待响应／client／写回超过看门狗阈值 |

调试状态至少包括：当前状态、当前描述符地址、DESC_ID、当前源／目的地址、已授权读数、已返回读数、已接受写数、各 client 等待拍数和各优先级授权计数。

## 9. RTL 分级实施与逐级验收

### 9.1 分级原则

最终接口、描述符和状态机规格保持不变，但 RTL 不一次性全部实现。按“核心先行、适配器逐个接入、每级独立验收”的顺序推进：

1. 第一级只实现 DMA 核心、通用描述符搬运和读写仲裁器，不同时调试真实外设。
2. 尚未接入的 SRAM、Buffer、量化器和 NICE 均使用软件模型或协议仿真 client，不写无功能的 RTL 空壳冒充通过。
3. 每一级都必须新增定向测试，并完整重跑此前所有回归；前一级未通过不得进入下一级。
4. 每级交付明确为：本阶段 RTL、testbench／软件模型、测试结果和未覆盖项。数值正确但存在死锁、协议断言或未测分支时不得验收。
5. 性能优化不得改变已验收的数据、描述符完成顺序和错误语义；时序变化需要单独记录。

### 9.2 分级总览

| 级别 | 新增 RTL | 软件模型／虚拟模块 | 核心验收目标 |
|---|---|---|---|
| R0 | 暂无，冻结规格和参考模型 | 描述符打包器、32 B 逻辑 SRAM、虚拟 client | 软件与 RTL 对描述符和 Beat 的解释一致 |
| R1 | `dma_core`、读仲裁器、写仲裁器 | 逻辑 SRAM、各类虚拟 client | DMA 核心搬运、仲裁、backpressure、abort 全部正确 |
| R2 | `dma_sram_adapter` | 通用 client 仍用模型 | 接入真实共享 SRAM RTL，通用读写逐 Beat 正确 |
| R3 | `dma_weight_adapter` | Activation／Quant 仍用模型 | Weight Buffer 填充和读回逐位正确 |
| R4 | `dma_activation_adapter` | Quant 仍用模型 | Activation Buffer 填充正确，Weight／Activation 仲裁正确 |
| R5 | 量化 DMA client、后台 QUANT 上下文 | Softmax／调度仍用 C++ | 量化双 outstanding、写回和量化／预取并行正确 |
| R6 | `e203_nice_dma_adapter` | 先用 NICE 协议模型，再接 E203 | doorbell、状态查询、abort 和存储排序正确 |
| R7 | 系统连接与控制逻辑 | Softmax／高层调度可继续用 C++ | DMA＋SRAM＋Buffer＋MXE＋量化器子系统运算正确 |
| R8 | 完整系统集成与必要修复 | 仅保留尚未实现的非 DMA 模块 | 完整单层 Attention 回归、带宽与周期报告通过 |

**执行状态（2026-11-03）：R0～R7 已完成并验收通过，包含 NICE 协议模型、真实 E203 CPU 在环，以及 DMA＋SRAM＋Buffer＋4-MXE＋量化器的 tile 级端到端闭环。**

- 实现目录：`dma_r1`。
- 验收报告：`dma_r1/DMA_R0_R1验收报告.md`、`dma_r1/DMA_R2验收报告.md`、`dma_r1/DMA_R3验收报告.md`、`dma_r1/DMA_R4验收报告.md`、`dma_r1/DMA_R5验收报告.md`、`dma_r1/DMA_R6验收报告.md`、`dma_r1/DMA_R7验收报告.md`。
- R1 基线：11 个测试组全部通过，标志为 `R0_R1_VALIDATION_PASS tests=11`。
- R2 适配器单测：37 项检查通过，标志为 `R2_SRAM_ADAPTER_PASS checks=37`。
- R2 真实 SRAM 在环回归：12 个测试组全部通过，包含 60 组随机二维读写，标志为 `R0_R2_INTEGRATION_PASS tests=12`。
- R3 独立测试：34 项检查、3 个 entry 通过，标志为 `R3_WEIGHT_ADAPTER_PASS checks=34 entries=3`。
- R3 真实 SRAM／仲裁／Buffer 集成测试：20 项检查、2 个 entry 通过，标志为 `R3_WEIGHT_INTEGRATION_PASS checks=20 entries=2`。
- R4 Activation 独立测试：34 项检查、3 个 entry 通过，标志为 `R4_ACTIVATION_ADAPTER_PASS checks=34 entries=3`。
- R4 Weight／Activation 并发集成测试：40 项检查通过，两类 Buffer 各生成 2 个 entry，标志为 `R4_WEIGHT_ACTIVATION_INTEGRATION_PASS checks=40 weight_entries=2 activation_entries=2 quant_grants=2`。
- R5 真实量化器集成：369 项检查通过，双 outstanding 峰值为 2，40 个 Weight entry 全部读回一致，标志为 `R5_QUANT_INTEGRATION_PASS checks=369 quant_blocks=4 weight_entries=40 max_outstanding=2 interleaves=15 quant_grants_during_weight=11 quant_done_during_weight=2`。
- R6 NICE 协议模型：109 项检查通过，覆盖 doorbell、8 次状态查询、abort 和 18 拍响应反压，标志为 `R6_NICE_ADAPTER_PASS checks=109 doorbells=1 aborts=1 status_queries=8 response_stalls=18`。
- R6 真实 DMA 集成：56 项检查通过，NICE 启动真实读写各 2 个数据 Beat，观测到 2 次真实完成和 1 次真实 abort，标志为 `R6_NICE_DMA_INTEGRATION_PASS checks=56 read_beat=2 write_beat=2 real_done=2 real_abort=1 abort_requests=4`。
- R6 真实 E203 CPU 在环：15 项检查通过，CPU 执行 16 次源数据 store、8 次描述符 store、`fence rw,rw`、NICE doorbell 和 5 次 STATUS 轮询，最终完成 2 Beat DMA 读取；实测最后写响应／fence／doorbell 分别在第 175／177／178 拍，标志为 `E203_CPU_DMA_INLOOP_PASS checks=15 source_stores=16 descriptor_stores=8 write_rsp_delay=4 last_store_rsp=175 fence=177 doorbell=178 done=1 max_outstanding=1 status_queries=5`。
- NICE 物理编码确定为 DOORBELL／STATUS／ABORT／CLEAR＝`funct3=7/5/4/6`；E203 所有 RTL 保持原始源码，testbench 通过完整高→低→高复位脉冲正确初始化 FIFO 的复位为 1 指针，单 outstanding 响应正常。
- R7 子系统联调：235 项检查通过，7 次真实 GEMM、4 次 NICE 描述符 DMA 和 1 次真实量化全部正确；MXE 输出写回、量化 code／scale 和下一 Activation Bank 再计算形成闭环，Bank 所有权冲突为 0，标志为 `R7_MXE_SUBSYSTEM_PASS checks=235 gemm=7 dma_done=4 quant=1 ownership_violations=0 cycles=369 reads=68 writes=65`。
- R7 阶段统计：fill／GEMM／写回／量化／refill 分别为 56／77／26／11／12 拍，读授权为 48／0／1／4／8 拍，写授权为 0／0／3／2／0 拍；授权拍不直接等同于有效载荷。
- 最新日志：`dma_r1/results/r0_r7_regression.log`、`dma_r1/results/e203_cpu_inloop.log`；复跑脚本：`dma_r1/run_r7.sh`、`dma_r1/run_e203_cpu_inloop.sh`。
- 当前完成范围不包含无 fence 反例、完整 SoC 外设、后台 QUANT 描述符上下文、描述符级顺序完成控制器、WEIGHT_FILL／ACTIVATION_FILL／QUANT 描述符链、Softmax 或完整单层 Attention 验收。

### R0：规格、参考模型与测试基础设施

**实现内容**

1. 冻结 32 B 描述符、逻辑 32 B 读写接口和 client tag 格式。
2. 编写软件描述符打包／解包函数，并生成合法／非法描述符测试向量。
3. 建立 32 B 逻辑 SRAM 参考模型、虚拟读写 client 和逐 Beat scoreboard。
4. 建立全局 watchdog、协议断言和随机 seed 记录机制。

**验收条件**

- 软件打包结果与手工位域计算一致。
- 参考模型能独立产生期望的读写地址、keep／strb、完成和错误事件。
- 后续每级都能复用同一套描述符向量和结果比较器。

### R1：DMA 核心与读写仲裁器——第一道独立验收

**实现内容**

1. `dma_core` 主状态机、2 项命令队列和描述符链。
2. GENERIC 连续／二维读写地址生成、部分末 Beat、行列计数和范围检查。
3. 读仲裁器：描述符与多个虚拟 client 的优先级、有界让出、每拍单授权和 tag 记录。
4. 写仲裁器：多个虚拟写 client 的 valid／ready、地址数据保持和每拍单授权。
5. 响应 credit、skid／FIFO、顺序完成、错误、abort 和在途排空。
6. 本级只保留一个前台描述符上下文；后台 QUANT 与下一描述符交叠在 R5 再加入。

**验证内容**

- 连续、二维、跨行、部分末 Beat、背靠背描述符和描述符链。
- 多虚拟 client 同时请求，覆盖优先级反转、长 burst、量化 client 防饿死和写冲突。
- 随机 SRAM ready、响应延迟、client ready／valid，特别覆盖响应已经在途时的 backpressure。
- 在 DESC_FETCH、XFER、DESC_DRAIN 等阶段注入 abort 和非法描述符。
- 与软件参考模型逐 Beat 比较地址、数据、tag、keep／strb、完成和错误。

**进入 R2 的硬性条件**

- R1 定向与随机测试全部通过，无未解释断言、死锁和超时。
- 每拍读／写授权均不超过一个；所有已授权读均恰好返回并被接收。
- abort／错误后无新授权、无残留 outstanding、无误正常完成。
- DMA 核心功能未验收前，不开始真实 SRAM／Buffer／量化器适配器联调。

### R2：共享 SRAM 适配器

**实现内容**

1. 实现 32 B 逻辑请求到两个 16 B SRAM 通道的转换。
2. 实现地址映射、32 bit strb 到两组 16 bit strb、同步一拍读和 tag 返回。
3. 用真实 `shared_sram_512kbyte` RTL 替换 R1 逻辑 SRAM 模型，通用 client 仍保留软件模型。

**验收条件**

- 跨 Bank、连续地址、read-first、部分写和背压测试通过。
- 真实 SRAM 与软件 SRAM 的最终镜像及逐 Beat 数据一致。
- 对齐的 32 B 访问不发生不必要的同 Bank 冲突；R1 全回归继续通过。

### R3：Weight 复用 Buffer 适配器

**实现内容**

1. 实现 Weight 的 code／scale 地址生成、响应收集和 4 block→1056 bit entry 重组。
2. 接入 Weight Buffer，先独立验证填充与读回，不接完整 MXE 运算。
3. 实现尾部不足 4 block 的零填充、bank／entry 边界和所有权检查。

**验收条件**

- 每个 bank／entry、1024 bit data 和 32 bit scale 与参考模型逐位一致。
- 填充过程中不写活跃 bank，地址不跨 bank 自动翻转。
- R1～R2 全回归通过，Weight 与并发 Activation／Quant 模型的读仲裁无协议错误。
- 当前 R3 使用适配器直接配置接口完成验收，`WEIGHT_FILL` 描述符解析链留待后续系统集成；abort／异常响应故障注入不计入本次通过范围。

### R4：Activation 复用 Buffer 适配器

**实现内容**

1. 实现 Activation 的 4 block→1024 bit data＋32 bit scale entry 重组；因两类 Buffer packing 相同，复用 R3 的公共重组引擎，但两类适配器各自独立实例化。
2. 接入真实 Activation Buffer，验证独立填充、读回和尾部零填充。
3. 打开 Weight／Activation 同优先级并发请求和 Quant 协议模型，验证统一读仲裁、单拍单授权和有界让出；Generic 仍由 R1 回归覆盖。

**验收条件**

- 两个复用 Buffer 的填充内容、顺序和 bank 所有权全部正确。
- 同级 Weight 优先，Weight 完成后 Activation 正常继续；并发填充期间 Quant 能获得授权和响应，无永久阻塞。
- R1～R3 全回归通过。
- 当前 R4 使用适配器直接配置接口完成验收，不包含 ACTIVATION_FILL 描述符链、abort／异常响应故障注入或真实量化器。

### R5：量化器接入与双 outstanding

**实现内容**

1. 已接入真实量化器块请求、4 Beat 读响应和 data／scale 独立写回。
2. 已验证两个块级 outstanding、buffer tag、last 检查和原位量化地址生成。
3. 已新增 `dma_quant_read_adapter`，在两个 buffer 活跃时按 Beat 交替展开请求，并对不可接收的 SRAM 响应给出协议错误。
4. 后台 QUANT 上下文和描述符级顺序完成暂存尚未实现，不计入当前 R5 验收；后续在系统描述符联调前补齐并单独验证。

**验收结果**

- 4 个量化块与既有黄金向量逐位一致，每块恰好 4 个读 Beat；双 buffer 各 8 Beat，响应发生 15 次交错。
- data-first 和 scale-first 两种写回顺序均通过，块完成 ID 为 `10、11、12、13`，仅最后一块 `done_last=1`。
- 量化与长 Weight 预取并行时每拍最多一个 32 B 读 grant；Weight 忙时观察到 11 次量化读授权和 2 次量化完成，40 个 Weight entry 全部读回一致。
- R5 共 369 项检查通过，R1～R4 全回归通过。
- 当前验收边界为真实量化器直接请求路径，不宣称后台描述符上下文或描述符级完成顺序已经通过。

### R6：NICE 适配器与 E203 控制联调

**已实现并验收的协议模型、真实 DMA 集成与 CPU 在环阶段**

1. 已实现 `e203_nice_dma_adapter` 和独立 NICE 协议模型。
2. 已验证描述符 doorbell、命令接收快速响应、8 次状态查询、中断、状态清除和 abort。
3. 已验证请求字段保持、18 拍累计响应反压、非法指令无 DMA 副作用；NICE 不传输矩阵数据。
4. NICE 协议模型共 109 项检查通过。
5. 已通过 `dma_r6_nice_top` 接入真实 DMA 核心、读写仲裁器和真实 512 KiB 共享 SRAM，外部直接 `cmd_*` 已移除，所有 DMA 命令只能经 NICE 进入。
6. 已验证 NICE doorbell 启动真实 50 B 读、写描述符，各传输 2 个数据 Beat，读数据、keep／last 和写后 SRAM 读回全部正确。
7. 已验证 4 个读请求占满 credit 后的真实 abort：响应不等待 drain，最终仅产生一次 `0x08` 错误，无新增请求、残留输出或伪完成，状态可清除。
8. 修复 `dma_task_cfg_regs.error_valid` 持续置位问题，错误事件现保持单周期脉冲语义。
9. 真实 DMA 集成共 56 项检查通过，R0～R5 全部历史回归保持通过。
10. 已接入真实 `e203_cpu_top`、system-bus ICB 桥和同一套真实共享 SRAM，完成 16 次源数据 store、8 次描述符 store、fence、doorbell、5 次 STATUS 轮询和 DMA 数据检查，共 15 项检查通过。
11. 实测最后写响应、fence 提交、doorbell 握手分别为第 175、177、178 拍，doorbell 时 24 个写响应已全部完成。
12. NICE 操作物理编码采用 `funct3=7/5/4/6`；E203 所有 RTL 保持原始源码，testbench 的完整高→低→高复位脉冲使 FIFO 复位为 1 的哨兵位和指针正确初始化，单 outstanding 响应正常。

**剩余系统边界**

1. 历史 DMA 回归当前仍使用原直接命令接口，不宣称全部已改为 NICE 启动；系统集成阶段需补充关键用例的 NICE 启动回归。
2. 当前只验证带 fence 的正向软件顺序，不包含无 fence 反例、完整 SoC 外设或 NICE memory channel。

### R7：MXE 子系统联调

**状态：已完成并通过 tile 级验收。**

**实现内容**

1. 连接 DMA、真实共享 SRAM、两类复用 Buffer、4-MXE 和量化器。
2. Softmax 和高层调度可继续使用 C++ 模型，先验证单次 GEMM，再验证 Q／K／V、QKᵀ 和 PV 数据流。
3. 对 MXE 输出写回、量化输入和下一次复用 Buffer 填充进行端到端检查。

**验收条件**

- 各矩阵的地址、尺寸、bank 切换、量化数据和 MXE 结果与参考模型一致。
- 不出现计算读取与 DMA 填充同一活跃 bank 的所有权冲突。
- 输出各阶段周期和带宽分解，能够定位等待来自 DMA、量化器还是 MXE。

**验收结果**

1. 新增 `dma_r7_mxe_top` 和端到端 testbench，235 项检查、7 次 K=32 GEMM、4 次 NICE 描述符 DMA 和 1 次真实量化全部通过。
2. 单次 GEMM 的 16 个 FP32 均为 32.0；真实量化得到 code `0x78`、scale `0x7c`，反量化仍为 32.0。
3. 量化结果填充 Activation Bank 1 后再次计算，MXE0 输出 512.0，其余三路输出 32.0，全部逐位正确。
4. Q／K／V、QKᵀ、PV tile 分别使用不同 Weight entry，输出 32.0／64.0／128.0／256.0／512.0，与参考模型一致。
5. `ownership_violations=0`；总测试 369 拍、68 个读授权、65 个写授权。阶段周期与授权分解见 `dma_r1/DMA_R7验收报告.md`。
6. R0～R6 全量历史回归通过。MXE 既有 `max32_exp.v` 的一条 `UNOPTFLAT` lint 警告保留为后续签核事项，不以功能通过替代警告审查。

当前结果只覆盖 K=32、4×4 输出 tile；完整矩阵尺寸、多 tile 调度、Softmax 和完整单层数值／带宽验收由 R8 完成。

### R8：完整单层 Attention 与最终回归

**状态：已完成顺序真实子系统版本并验收通过。**

**实现内容**

1. 新增独立 `attention_main_r8.cpp` 和 `Makefile.r8`，用真实 DMA RTL 替换对应软件 DMA 行为，旧基线保持不变。
2. FP32 源矩阵、MXE 输出写回和最终输出读回均经 NICE doorbell 启动真实 Generic DMA；描述符初始化继续由 `init_wr_*` 模拟普通 store。
3. Weight／Activation 适配器执行全部复用 Buffer 填充；真实 MXE、共享 SRAM 和量化器 RTL 保持不变，Softmax 和高层顺序调度继续由 C++ 建模。
4. R7 顶层仅增加统一 SRAM 握手及量化写回观测端口；加入后 R0～R7 全量回归保持通过。
5. 尾部不足四行的 group 按硬件顺序显式插入零块，避免有效 K-block 被移入 padding lane。

**验收结果**

1. 完整 `X→Q/K/V→QKᵀ/8→Softmax→P→PV` 通过，连续两次运行 JSON 完全一致。
2. 1770 个量化块逐位正确，最大 outstanding 为 2；16 条 Generic DMA、12 次 Buffer 填充和最终 25344 B 输出读回全部通过。
3. PV 对 FP32 相对 L2 为 `0.02239878952`；MXE RTL 对 packed C++ 最大相对 L2 为 `9.485753371e-6`，均与旧基线逐项一致。
4. 顺序调度实测 32134 cycles，即 214.226667 μs@150 MHz；MXE 发射占比 16.3378%。该结果不与旧 6995-cycle 并行阶段级估算混为同一口径。
5. 真实读／写授权为 12768／14624 拍，有效读／写为 332936／412664 B，平均有效带宽为 10.3609／12.8420 B/cycle。
6. 29 个阶段、15 个硬件活跃区间和更新后的时间流程图已落盘；详见 `dma_r1/DMA_R8验收报告.md`。

**边界与后续**

1. 当前 R8 是功能优先的顺序调度，不包含跨阶段量化／预取／MXE 重叠，也不宣称完整 SoC 或最低延迟签核。
2. R8 顶层使用 NICE 协议模型，Softmax 和高层调度仍为 C++；真实 E203 CPU 在环结果沿用 R6。
3. 下一阶段先实现双 Bank 预取和量化／MXE 并行并保持本数值回归，再进行 SMIC40、150 MHz DC PPA 评估，本计划不预填综合结果。

### R9：离线 MXFP8 输入与并行单层数据流

**状态：已完成并通过数值、协议、周期、带宽及重复性验收。**

**实现内容**

1. X、Wq、Wk、Wv 按外部离线量化输入处理，内部量化器对这四项的请求数为 0；Q、K、V、P 仍使用真实量化器 RTL。
2. 新增 `dma_quant_buffer_packer` 和 `dma_r9_parallel_top`，将量化 data／scale 双流按四个 block 组成 1056 bit entry，直接写入非活跃复用 Bank，不再经共享 SRAM 二次中转。
3. Q／K／P 使用行块连续 FP32 布局；V 使用输出 K-block→列的 32768 B 对齐布局，保证后续权重量化源块连续。
4. Q／K／V／P 的 Generic DMA 写回改为流式高水位放行，量化请求不得越过已写接受数据；Wk／Wv 预取、量化、Softmax 与 MXE 按依赖重叠。
5. S 不进入共享 SRAM；Softmax 使用两行组队列和 32 cycles／四行行组的 C++ 周期模型。P 分为 P_lo 64 行和 P_hi 35 行，P_hi 量化与 PV_lo 重叠。
6. 尾部不足四行时按 `row/col group→K-block→lane` 顺序显式提交零块。Q／K 各 2 个、P_hi 4 个 padding 块，共 8 个；真实块 1048 个，总请求 1056 个。

**验收结果**

1. `R9_VALIDATION_PASS`，连续两次运行 JSON 逐字节一致；1048 个真实量化块逐位正确，最大 outstanding 为 2。
2. PV 对 FP32 相对 L2 为 `0.02239878952`；MXE RTL 对 packed C++ 最大相对 L2 为 `9.485753371e-6`，均与 R8 一致。
3. 核心实测 8032 cycles，即 53.546667 μs@150 MHz；MXE 发射 5250 cycles，占比 65.3635%。
4. 核心真实读／写授权为 4742／4990 拍，有效读／写为 143808／159680 B，平均有效带宽为 17.9044／19.8805 B/cycle。
5. SRAM 预装、初始 X／Wq 填充和最终读回分别为 1170、659、830 cycles，均与核心区间分开报告。
6. 4 次离线操作数 adapter 填充、5 次直接量化 Bank 填充、6 条核心写描述符和 2 条读回描述符全部通过；O_lo／O_hi 读回逐位一致。
7. 详见 `dma_r1/DMA_R9验收报告.md` 和 `attention_dataflow_model/results/quantizer_mxe_timeline_r9.png`。

**边界与后续**

1. R9 的 8032-cycle 核心结果不能与不同输入前提、不同计时边界的 R8 总周期直接作为同口径 SoC 加速比。
2. Softmax 和高层调度仍为 C++；R9 不包含真实 E203 CPU，也不宣称完整 12 层或 Softmax RTL 签核。
3. P_lo 量化仍存在未隐藏尾延迟；后续优化需保持本数值回归，并为跨阶段配置增加可靠的完成事件处理。
4. 新增 packer 的 abort／随机反压和 R9 集成版本 DC PPA 尚未单独签核。

## 10. 验证计划与验收标准

### 10.1 单元与协议测试

| 类别 | 必测内容 | 通过条件 |
|---|---|---|
| 描述符 | 32 B 取指、所有保留位、DESC_ID、链尾、NEXT、自环、链长超限 | 合法链顺序执行；非法链精确报错 |
| 连续搬运 | 32 B 整数倍、非整数倍、单 Beat、多 Beat | 地址、数据、keep／strb 与参考模型一致 |
| 二维搬运 | 多种源／目的 stride、跨 Bank、跨行、末行 | 每个行起点和总字节数正确 |
| 通用写 backpressure | 随机 client valid 和 SRAM ready | 不丢数据、不重复写、不出现地址数据错位 |
| 读 backpressure | 随机 client ready，覆盖响应已在途的情况 | FIFO 不溢出，所有响应最终接收 |
| 双 outstanding | 两个量化块交错响应、last、buffer 选择 | 每块恰好 4 Beat，完成顺序正确 |
| Buffer 重组 | 完整 4 block entry、尾部不足 4 block、bank／entry 边界 | 1056 bit 内容和零填充逐位正确 |
| 仲裁 | 描述符、Weight、Activation、Generic、Quant 同时请求 | 每拍最多一个 32 B 读授权；优先级和有界让出符合规则 |
| 背靠背描述符 | 前一描述符 drain 与下一描述符准备交叠 | 完成顺序不乱，bank 所有权不冲突 |
| abort／错误 | 各阶段 abort、非法地址、响应错误、量化器错误 | 不新发请求，在途排空，无死锁 |

### 10.2 SVA／仿真断言

1. 每拍逻辑读授权数 ≤1，逻辑写授权数 ≤1。
2. 所有读请求地址 32 B 对齐且位于共享 SRAM 范围。
3. 每个已授权读在有限时间内恰好返回一次，tag 保持。
4. 响应 FIFO credit 不为负，FIFO 不上溢／下溢。
5. 量化每个 buffer 的 Beat 计数始终在 0～3，last 只出现在第 4 Beat。
6. Weight／Activation entry 计数不超过 128，且只写非活跃 bank。
7. 写握手前地址、数据和 strb 保持稳定。
8. 描述符完成严格按接收顺序，任何错误／abort 后不产生伪正常完成。
9. `busy` 只有在所有在途计数归零后才可清零。
10. 所有测试设置全局 watchdog，禁止静默挂死。

### 10.3 随机测试

- 随机描述符长度、行数、合法 stride 和尾部长度。
- 随机 SRAM／client ready 抖动，以及量化 data／scale 写 ready 的不同组合。
- 随机高优先级 burst 与量化请求同时到达，检查量化不会永久饿死。
- 随机非法字段注入，核对错误码、错误地址和 DESC_ID。
- 每个随机用例保存描述符、初始 SRAM 镜像和最终 SRAM／Buffer 镜像，保证可复现。

### 10.4 与 C++ DMA 参考模型对比

先进行逐 Beat 比对，再比较最终结果：

- 读授权地址、client、buffer、last 和授权周期。
- 写地址、256 bit data、32 bit strb 和完成顺序。
- Buffer bank／entry、data 和 scale。
- 有效载荷字节数、总线授权 Beat 数、各 client 等待拍数。
- 描述符完成和错误事件。

允许为优化而改变合法的仲裁顺序，但若改变时序，必须重新记录时序基线；数据和完成顺序不得因此改变。

### 10.5 完整单层 Attention 回归基线

当前参考结果来自 `attention_dataflow_model/results/attention_results.json`，替换 DMA 后至少满足：

| 项目 | 当前基线／验收要求 |
|---|---|
| 总体验证状态 | `PASS`，所有分层检查通过 |
| 量化结果 | 1770 个量化块与原 C++ 数值模型逐位一致 |
| PV 对 FP32 相对 L2 误差 | 2.239878952%，替换 DMA 后不得因搬运错误改变 |
| MXE RTL 对 packed C++ 最大相对 L2 | 9.485753371e-6，保持数值一致 |
| 统一读带宽 | 32 B/cycle，每拍最多一个 32 B 读 grant |
| 当前有效读取字节 | 153350 B，其中 Activation 6534 B、Weight 12672 B、量化 134144 B |
| 当前读授权 | 9 个任务、4793 个读授权周期 |
| 当前阶段级总耗时 | 6995 cycles，即 46.633 μs@150 MHz |

6995 cycles 是当前阶段级参考值，不是完整 SoC signoff 延迟。DMA RTL 引入真实描述符读取、仲裁和 backpressure 后，允许周期数发生可解释变化，但必须重新输出：

1. 各阶段开始／结束周期。
2. 各类读的有效字节、授权 Beat 和带宽利用率。
3. MXE、量化器、Buffer 填充和描述符读取的并行区间。
4. 量化等待、权重预取等待和写回等待的分解。
5. 更新后的 MXE／量化器时间流程图。

只有功能、数值和协议全部通过后，才把性能变化归因于 DMA 微架构；不能仅凭总周期接近就判定 DMA 正确。

## 11. 本阶段交付物与最终验收清单

本阶段只交付本设计计划。后续实现阶段的交付物应包括：DMA RTL、client／NICE adapter、描述符软件打包参考、单元与随机 testbench、逐 Beat 对比结果、完整单层 Attention 回归报告和时序带宽图。

设计评审通过前必须确认：

- [ ] 32 B 描述符每个位域均有唯一解释，保留位和非法组合明确。
- [ ] SRAM 32 B 逻辑接口与两个 16 B 物理通道的映射无歧义。
- [ ] 量化器双 outstanding 与普通读 credit 的概念没有混淆。
- [ ] SRAM 不可反压的读响应始终有接收空间。
- [ ] Weight／Activation 的 code、scale 和 1056 bit entry 重组规则明确。
- [ ] 量化与权重预取可以共享单物理端口并保留必要并行，完成仍有序。
- [ ] abort／错误不会留下未接收响应、误完成或永久 busy。
- [ ] NICE 只承担轻量控制，opcode 映射留在适配层。
- [ ] 完整回归同时检查数值、逐 Beat 协议和带宽时序，而不是只检查最终矩阵。
