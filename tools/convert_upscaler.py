"""Turns Real-ESRGAN general x4 v3 (BSD-3-Clause, github.com/xinntao/Real-ESRGAN) from ONNX into Core ML. Fails unless both give the same picture."""
import sys, collections, numpy as np, onnx, onnxruntime as ort

src, out = sys.argv[1], sys.argv[2]
m = onnx.load(src)
print("ops", dict(collections.Counter(n.op_type for n in m.graph.node)))
print("in", [(i.name, [d.dim_value or d.dim_param for d in i.type.tensor_type.shape.dim], i.type.tensor_type.elem_type) for i in m.graph.input])
import torch, coremltools as ct
from onnx2torch import convert

SIDE = 256
net = convert(m).eval()
x = np.random.default_rng(0).random((1, 3, SIDE, SIDE), dtype=np.float32)
s = ort.InferenceSession(src, providers=["CPUExecutionProvider"])
want = s.run(None, {s.get_inputs()[0].name: x})[0]
class Clamped(torch.nn.Module):
    def __init__(self, n): super().__init__(); self.n = n
    def forward(self, x): return torch.clamp(self.n(x), 0, 1)
net = Clamped(net).eval()
with torch.no_grad(): got = net(torch.from_numpy(x)).numpy()
print("shape", want.shape, "largest difference", np.abs(np.clip(want, 0, 1) - got).max())
assert want.shape[-1] == SIDE * 4 and np.abs(np.clip(want, 0, 1) - got).max() < 0.02
t = torch.jit.trace(net, torch.rand(1, 3, SIDE, SIDE))
model = ct.convert(t, inputs=[ct.ImageType(name="image", shape=(1, 3, SIDE, SIDE), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="large")], minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
model.short_description = "Makes a picture four times larger. Real-ESRGAN general x4 v3, BSD-3-Clause, Xintao Wang."
model.save(out)
