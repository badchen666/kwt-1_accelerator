# KWT-1浮点参考与数值验证工程

当前完成加速器前置工作P0-1至P0-6。正式结果见 `artifacts/acceptance.json` 和 [验收报告](../docs/软件模型前置工作验收报告.md)。数值后端尚未选定，未实现的接口会抛出 `NotImplementedError`。

## 环境和执行

已验证：Windows x64、Python 3.9.12、TensorFlow CPU 2.10.1、Addons 0.18.0、NumPy 1.23.5、SciPy 1.10.1。全部依赖含pip/setuptools固定在 `requirements.lock.txt`。根目录运行：

```powershell
./software/bootstrap.ps1 -Python python
./software/run_acceptance.ps1
```

bootstrap默认在线安装；若存在 `software/wheelhouse/`，自动使用本地包，也可显式指定 `-Online` 或 `-Offline`。虚拟环境、wheel和下载缓存不进入Git。其他操作系统或Python版本需单独验证。

默认阶段为smoke。`-Stage evaluate/calibrate/all`先准备固定数据，完整all结束后重新生成总验收报告。命令非零表示本次未通过，不能根据旧报告宣称本次成功。

## 数据和来源

smoke携带44条真实WAV，另4条生成静音为全零16000点FP32。优先读完整数据目录，缺失时读 `tests/fixtures/audio/`；每次评估核对波形哈希。所有音频按int16/32768解码，取前16000点、右侧补零，训练增强全部关闭。

`artifacts/manifests/`保存原始枚举、training/validation/testing及smoke/calibration子集。unknown沿用官方固定代码和实际枚举顺序，不能仅凭seed重新随机选择。testing只建索引审计，不用于调参。

完整阶段自动恢复数据，也可手动执行：

```powershell
$env:PYTHONPATH = "$PWD/software"
./software/.venv/Scripts/python.exe -B -u -m kwt.prepare full
```

URL、字节数和SHA-256固定在 `provenance/dataset_archive.json`。下载可续传，校验失败禁止解压。full仅恢复固定验证/标定成员，原包属于可删除缓存。重新生成全量清单和10万余条音频的格式/说话人审计：

```powershell
./software/.venv/Scripts/python.exe -B -u -m kwt.prepare audit
```

audit沿用冻结枚举并顺序扫描原包，再生 `audio_inventory.json`；库存表不提交。官方600条清单尚未提供，不能将验证集称作官方600条。

## 参考接口

`Reference`直接调用固定提交的官方网络：变量先填NaN，再恢复权重；要求当前对象全部匹配，全部模型张量与checkpoint规范路径原始数组完全相同。训练优化器状态排除并记录，不执行优化器或梯度。旧Keras别名兼容警告不能替代逐变量检查。

```text
frontend_float:    [B,16000] -> [B,99,64]
encoder_float:    [B,99,64] -> [B,99,64]
classifier_float: [B,99,64] -> [B,12]
```

最后完整99×64输出保留在提取CLS之前。`run(..., observe=True)`返回MFCC、边界和全部检查点。`kwt.replay`只读导出数组，通过NumPy/SciPy独立重放一层、十二层及分类头。逻辑为 `Y=X@W+b`，FP32、LN ε=1e-6、精确erf GELU。

## 可再生产物和比较

smoke或完整评估再生 `artifacts/parameters/`、`artifacts/vectors/`、预测NPZ和点积向量，均被Git忽略；保留JSON摘要和固定清单。三条详细向量覆盖静音、unknown、目标词，含全部12层算子。

标定1024条training样本：min/max/均值/标准差/直方图扫描全部元素，绝对分位数取每样本至多64个固定位置，为近似估计。512→1024全部算子p99变化≤25%作为初轮稳定性判断，不冻结最终量化范围。MAC与最低字节量不代表周期或PPA。

`kwt.selftest`以故障注入检查比较器、非有限值、百分点计算及流式统计。浮点模式报告最大绝对误差、RMSE/NRMSE、首个差异及非有限值；原始编码用bits模式：

```powershell
./software/.venv/Scripts/python.exe -B -m kwt.compare_files reference.npz candidate.npz --mode bits --output diff.json
```

预测比较先核对sample_id和label顺序，Top-1差值按百分点报告，研究生门槛为下降≤2个百分点。饱和/溢出由候选后端显式记录，不能从解码值猜测。
