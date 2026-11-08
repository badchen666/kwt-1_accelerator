# GELU Q8.8 RTL 接口冻结

## 1. 数值合同

合同 ID：`GELU-Q88-LUT512-Q20-RNE-RTL4-v1`。

- 输入、输出均为有符号 S16.F8（Q8.8），整数码范围 −32768～32767。
- 当 `x >= 2048`（x≥8）时，`y=x`；当 `x <= -2048`（x≤−8）时，`y=0`。
- 其余输入使用 513 点 Q20 LUT，步长为 8 个 Q8.8 码（1/32）。
- `offset=x+2048`，`index=floor(offset/8)`，`fraction=offset mod 8`。
- 先计算 `delta*fraction` 并对 3 位小数执行有符号 RNE，再与 LUT 基点相加。
- 将 Q20 插值结果对 12 位小数执行有符号 RNE，得到 Q8.8 输出。
- 所有舍入均按绝对值舍入、再恢复符号；不经过 FP32。
- LUT 与既有 `gelu_q20.hex` 一致，SHA256：`9fa6b3f1e72f5b451d520b4afe94dd74c66f6fd6cb350101faa7c7b48cbdba43`。

## 2. 单 lane 接口

模块：`vxe_design/rtl/gelu_q88.sv`。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `s_valid/s_ready` | 输入/输出 | 1 | 输入 ready/valid 握手 |
| `s_data` | 输入 | 16 | 有符号 Q8.8 输入码 |
| `s_tag` | 输入 | 32 | 用户标签，原样随流水传递 |
| `s_last` | 输入 | 1 | 用户包尾，原样随流水传递 |
| `m_valid/m_ready` | 输出/输入 | 1 | 输出 ready/valid 握手 |
| `m_data` | 输出 | 16 | 有符号 Q8.8 GELU 结果 |
| `m_tag/m_last` | 输出 | 32/1 | 对齐后的标签与包尾 |
| `busy` | 输出 | 1 | 流水内存在有效事务 |

四级弹性流水，满速 II=1；任一级反压时，后续未被接受的输出及其标签必须保持稳定。

## 3. 八 lane 接口

模块：`vxe_design/rtl/gelu_q88_8lane.sv`。

每拍处理 4 行×2 列，`x_data/y_data` 的 lane 顺序为 `row*2+column_offset`，每 lane 16 位。元数据包括 5 位行组、4 位行有效、7 位列对地址（0～127）和包尾。8 个 lane 共用同一组 ready/valid，不允许单独提前接受。

内部标签布局冻结为：`[0]=last`、`[7:1]=pair_index`、`[12:8]=row_group`、`[16:13]=row_valid`，其余位为零。

## 4. FFN1 后段接口约定

完整链路为：16 lane ACC65→Q8.8 RNE→Q8.8 bias→S Vector Buffer→8 lane GELU→32 元素 Block max-abs/scale→signed E4M3 RNE→1024 位 MXFP8 Entry。

- FFN1 每行 256 列，每个四行组有 128 个列对、8 个 Block。
- Block 内仍为 32 元素；Entry 内仍为 4 行×32 个 E4M3，另含 4 个 E8M0 scale。
- `fill_entry=row_group*8+block_index`，地址范围 0～199。
- 无效填充行输出 0x80，scale=127；有效数据不得依靠饱和隐藏溢出，转换或 bias 溢出必须报错。
- Softmax 的 S Vector Buffer 默认参数和默认行为保持不变；FFN 实例仅扩展列标签参数。

## 5. 验收门禁

1. 单 lane 遍历全部 65,536 个输入码，输出、标签和包尾逐位一致。
2. 满速与随机反压两种场景均通过， stalled 输出保持稳定。
3. 真实 KWT-1 layer-0 的 99×256 FFN1 数据接入完整链路。
4. 25×64 个 ACC tile 的 bias 后 Q8.8、25×128 个 GELU 向量、200 个 MXFP8 Entry 全部与整数 Golden 逐位一致。
5. 默认 S Vector/Softmax 回归不得因参数扩展而失配。

## 6. 反压与 Bank 保持规则

- FFN 链路以 `acc_valid && acc_ready` 接收 ACC tile；`acc_ready` 来自 S Vector Buffer 的容量指示，禁止在反压期间继续发射。
- `block_start` 只启动编码，不表示源 Block 已被消费。`block_ready` 仅在第 16 个编码拍、且输出寄存器允许前进时有效。
- 从 Block 启动到最后一个编码拍，源 Block 及其 Buffer Bank 必须保持有效，防止后续 Block 覆盖正在序列化的数据。该规则不增加额外 2,048 位 Block 副本。
- `fill_valid && !fill_ready` 时，`fill_bank/fill_entry/fill_data/fill_scale/fill_last` 必须保持稳定。
- 每 Block 序列化约 17 拍；这是消除额外副本后的当前实现代价。

## 7. 实测验收结果

验收状态：**PASS**。仿真器为 Verilator 5.052。

| 测试 | 结果 | 关键实测数据 |
|---|---|---|
| 单 lane 全输入码 | PASS，0 失配 | 满速和随机反压各遍历 65,536 码；分别 65,541、80,665 周期 |
| 真实 FFN1 后段完整链路 | PASS，0 失配 | 1,600 个 ACC tile、3,200 个 GELU 向量、200 个 MXFP8 Entry；协议与数值错误均为 0 |
| 完整链路满速 | PASS | 3,427 周期，0 次输出反压，0 个输入气泡 |
| 完整链路随机反压 | PASS | 3,584 周期，157 次输出反压，427 个输入气泡； stalled 输出保持稳定 |
| 默认共享 Buffer 回归 | PASS | 乒乓读写、模式切换、128 个随机地址、1R1W 与同地址碰撞均通过 |
| 默认 LayerNorm N5 全回归 | PASS | 4,368 行、34,944 个 Y Entry、2,184 个 MXFP8 Entry；定向 99 行／50 Entry 均通过 |

完整链路输入来自真实 KWT-1 layer-0 `sample00_down` 数据，经当前 Attention 与 Q8.8 LUT LayerNorm 得到 X1，再使用 W1／b1 生成 ACC65 Golden。bias 后 Q8.8、GELU 向量、MXFP8 code／scale／地址均与整数 Golden 逐位一致。

**周期口径：**3,427／3,584 周期仅表示独立的 ACC65→bias→S Vector→GELU→MXFP8 后段链路，不包含 MXE 矩阵计算、DMA 或共享 SRAM 系统调度，不能作为完整 Encoder 周期数。

机器可读验收摘要及向量哈希见 `vxe_design/results/gelu_q88_rtl/summary.json`。
