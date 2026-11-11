"""把 DdddOcr.mlpackage 的权重从 FP32 压成 FP16 存储（体积约减半），计算精度不变。

  uv venv --python 3.12 .venv && uv pip install --python .venv/bin/python coremltools numpy
  .venv/bin/python scripts/ocr_fp16_weights.py <原 DdddOcr.mlpackage> <输出 .mlpackage>

输入是 FP32 原模型：工程里现在放的已是本脚本的输出，原模型在 git 历史里
（BugaoshanSwift/Resources/DdddOcr.mlpackage 在 2026-11-09 换成 FP16 存储之前的版本）。

做法：把每个较大的 FP32 权重常量换成 constexpr_cast——文件里存 FP16，加载时还原成 FP32，
所有运算（卷积、LSTM、全连接）仍按 FP32 计算。与原模型的差别只有权重本身舍入到半精度
（相对误差约万分之三），中间结果不降精度。
没有用 coremltools 的「FP16 计算精度」转换：那会让卷积等运算按半精度计算、误差逐层累积，
而且 LSTM 在这一代模型规格（iOS 16 opset）里只支持 FP32，它的权重（16.8 MB）仍不会被压缩。
"""
import os, shutil, sys
import numpy as np
import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.frontend.milproto.load import load as milproto_load

src, dst = sys.argv[1], sys.argv[2]
MIN_ELEMENTS = 1024   # 小常量（偏置、形状参数等）不动：省不了多少，偏置保持全精度

model = ct.models.MLModel(src, skip_model_load=True)
spec = model.get_spec()
prog = milproto_load(spec, specification_version=spec.specificationVersion,
                     file_weights_dir=model.weights_dir)
target = {7: ct.target.iOS16, 8: ct.target.iOS17, 9: ct.target.iOS18}[spec.specificationVersion]

block = prog.functions["main"]
replaced, saved = 0, 0
with block:
    for op in list(block.operations):
        if op.op_type != "const":
            continue
        var = op.outputs[0]
        value = var.val
        if not isinstance(value, np.ndarray) or value.dtype != np.float32 or value.size < MIN_ELEMENTS:
            continue
        assert np.abs(value).max() < 65504, f"{var.name} 超出半精度范围"
        users = list(var.child_ops)
        if not users:
            continue
        packed = mb.constexpr_cast(source_val=value.astype(np.float16), output_dtype="fp32",
                                   before_op=users[0], name=var.name + "_fp16")
        block.replace_uses_of_var_after_op(anchor_op=op, old_var=var, new_var=packed)
        block.remove_ops([op])
        replaced += 1
        saved += value.nbytes // 2
print(f"改为 FP16 存储的权重: {replaced} 个，省 {saved / 1e6:.1f} MB")

final = ct.convert(prog, convert_to="mlprogram", compute_precision=ct.precision.FLOAT32,
                   minimum_deployment_target=target, pass_pipeline=ct.PassPipeline.EMPTY,
                   skip_model_load=True)
meta = spec.description.metadata
final.short_description = meta.shortDescription
final.author = meta.author
final.license = meta.license
final.version = meta.versionString
if os.path.exists(dst):
    shutil.rmtree(dst)
final.save(dst)
out = final.get_spec()
print("规格版本:", out.specificationVersion)
for item in list(out.description.input) + list(out.description.output):
    print("  ", item.name, list(item.type.multiArrayType.shape), item.type.multiArrayType.dataType)
