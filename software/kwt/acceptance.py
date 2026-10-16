"""Fail-closed P0 acceptance and reviewable report generation."""
import json
from .common import ROOT,OUT,save_json,sha256

def load(name):
    return json.loads((OUT/name).read_text(encoding='utf-8'))

def main():
    data=load('data_audit.json');smoke=load('smoke.json');validation=load('validation.json');stats=load('calibration.json');restore=load('strict_restore.json');tests=load('selftest.json')
    hashes={p.name:sha256(p) for p in (OUT/'manifests').glob('*.jsonl')}
    assert smoke['manifest_sha256']==hashes['smoke.jsonl']
    assert validation['manifest_sha256']==hashes['validation.jsonl']
    assert stats['manifest_sha256']==hashes['calibration.jsonl']
    layout=load('parameters/layout.json')
    params=layout['tensors']
    vectors=load('vectors/layout.json')
    required_ops=['input','q','k','v','qk','score','softmax','pv','projection','residual1','ln1','ffn1','gelu','ffn2','residual2','ln2','ln1_variance','ln2_variance']
    expected={f'L{i:02d}/{op}' for i in range(1,13) for op in required_ops}
    assert expected.issubset(stats['tensors'])
    assert all(expected.issubset(v['tensors']) for v in vectors.values())
    requirements={
        'P0-1':dict(passed=restore['passed'] and restore['all_model_tensors_exact'],evidence=['assets.json','strict_restore.json','environment.json','inference_config.json'],description=f"{restore['trainable_variables']} inference variables exactly equal checkpoint; no optimizer execution"),
        'P0-2':dict(passed=data['passed'],evidence=['data_audit.json','manifests/','../../provenance/dataset_archive.json'],description='Official split and unknown/silence selection, frozen actual enumeration and ordered manifests; zero cross-split speaker overlap'),
        'P0-3':dict(passed=smoke['passed'] and validation['passed'],evidence=['smoke.json','validation.json','validation_predictions.npz','misclassified.json'],description=f"Full {validation['samples']} validation samples, Top-1 {validation['top1_percent']:.6f}%"),
        'P0-4':dict(passed=smoke['split_reconnect']['passed'] and all(v['passed'] for v in smoke['decomposition'].values()) and validation['split_consistency']['passed'],evidence=['smoke.json','vectors/','validation.json'],description='Waveform -> frontend -> full [99,64] encoder -> CLS classifier; split/reconnect agrees'),
        'P0-5':dict(passed=all(v['passed'] for v in smoke['replay'].values()),evidence=['parameters/fp32.npz','parameters/layout.json','vectors/layout.json','smoke.json'],description='All 12 layers and classifier replayed from exported arrays by independent NumPy/SciPy implementation'),
        'P0-6':dict(passed=stats['passed'] and stats['stability_512_to_1024']['passed'] and tests['passed'],evidence=['calibration.json','calibration_0512.json','selftest.json','dot_boundary_vectors.npz'],description='1024 training samples, all layers/operators, exact moments/histograms and sampled quantiles; comparator failure injection passes')}
    offline=load('offline_rebuild.json') if (OUT/'offline_rebuild.json').exists() else None
    report=dict(passed=all(r['passed'] for r in requirements.values()),scope='Hardware-independent software prework P0-1 through P0-6',requirements=requirements,manifest_sha256=hashes,offline_rebuild=offline,limits=['Not an accepted integer/MXFP backend or RTL signoff','No final format, scales, approximation or memory layout frozen','Quantiles estimated from deterministic samples; min/max and moments/histograms exact','Official 600-sample list unavailable; test split not used for tuning or evaluation','Offline new-directory environment tested on this physical machine; actual second physical machine not tested','Large generated tensors, full audio inventory and environments are excluded from Git; regenerate with documented commands'])
    save_json(OUT/'acceptance.json',report)
    macs=dict(qkv=3*99*64*64,attention_qk=99*99*64,attention_pv=99*99*64,attention_output=99*64*64,ffn1=99*64*256,ffn2=99*256*64)
    save_json(OUT/'operator_inventory.json',dict(per_layer_macs=macs,encoder_macs_per_sample=12*sum(macs.values()),mac_definition='one multiplication and accumulation counted as one MAC; no cycle/area claim',fp32_encoder_input_bytes=99*64*4,fp32_encoder_output_bytes=99*64*4,fp32_encoder_parameter_bytes=sum(__import__('math').prod(v['shape'])*4 for n,v in params.items() if n.startswith('L')),per_layer_activation_shapes={'qkv':[99,64],'scores':[99,99],'ffn':[99,256]},minimal_encoder_transfer_policy='input+output+weights once; cache reuse and physical packing not assumed'))
    lines=['# KWT-1 软件前置工作验收报告','', '验收范围：工作清单 P0-1 至 P0-6。结论：'+('通过。' if report['passed'] else '未通过。'),'', '| 项目 | 结果 | 实测证据 |','|---|---|---|']
    descriptions={'P0-1':'162个模型变量与checkpoint原始数组完全相同；独立CPU环境、推理配置与资产哈希已保存。','P0-2':'官方划分和unknown/silence规则；冻结实际枚举、成员和顺序；跨划分真实文件与说话人交集为零。','P0-3':f"固定完整{validation['samples']}条验证样本；准确率、逐类结果、混淆矩阵与误分类已保存。",'P0-4':'三段独立调用和重连一致；完整保留99×64编码器输出；全部12层算子拆分对照通过。','P0-5':'只读导出参数，以独立NumPy/SciPy实现重放全部12层和分类头，对齐官方输出。','P0-6':'1024条训练样本覆盖全部层/算子，统计与初轮稳定性通过；9项比较器/观测器故障注入检查通过。'}
    for n,r in requirements.items():lines.append(f"| {n} | {'PASS' if r['passed'] else 'FAIL'} | {descriptions[n]} |")
    lines += ['',f"全验证集：{validation['correct']}/{validation['samples']}，Top-1 **{validation['top1_percent']:.6f}%**。每类准确率、混淆矩阵和误分类见 `software/artifacts/validation.json` 与 `misclassified.json`。",'',f"48条12类 smoke：浮点拆分最大绝对误差 {smoke['split_reconnect']['max_abs_error']:.9g}；独立参数重放最大绝对误差 {max(v['max_abs_error'] for v in smoke['replay'].values()):.9g}。容差在运行前固定为 atol=rtol=2e-4；逐位模式按原始dtype与字节精确比较。",'',f"标定：1024条训练划分样本，无增强、无梯度。512→1024样本各算子p99的最大相对变化 {stats['stability_512_to_1024']['max_p99_relative_change']:.4%}；通过预设25%初轮观测稳定性门槛。最终量化范围仍需候选精度实验。",'', 'checkpoint带优化器状态，且旧Keras顺序层别名引发兼容警告。实际验收要求：所有推理变量先填NaN，调用官方load_weights后全部有限，全部当前对象匹配；每个变量还与checkpoint规范路径的原始数组逐项完全相同，所有非优化器模型张量和模型变量均一一覆盖。详见 `strict_restore.json`。','','数据按固定源码which_set及prepare_data_index生成；保存实际文件枚举、unknown成员与顺序。生成静音用独立sample_id、空路径、全零16000点FP32表示。所有真实音频（包括未入选unknown）采样率/通道/位宽/长度均已审计，三个划分说话人和真实路径交集均为零。','','数值后端尚未选定；四个编码/运行接口明确抛出不支持。当前通过的是浮点软件前置阶段，不代表RTL逐位、最终600条评测、完整硬件路线或PPA验收。','','复现入口与离线环境说明见 [software/README.md](../software/README.md)。机器可读验收门禁见 [acceptance.json](../software/artifacts/acceptance.json)。归档目录见 [archives/README.md](../archives/README.md)。']
    if offline and offline['passed']:
        lines += ['', '离线复现：在本机全新目录、全新虚拟环境、无Git元数据条件下，完全离线安装依赖后重跑48条smoke；依赖版本集合相同，保存的三条样本全部12层检查点逐元素相同。记录见 `software/artifacts/offline_rebuild.json`。尚未在第二台物理机器执行。']
    (ROOT/'docs/软件模型前置工作验收报告.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    print('P0 acceptance', 'PASS' if report['passed'] else 'FAIL',flush=True)
    raise SystemExit(not report['passed'])

if __name__=='__main__':main()
