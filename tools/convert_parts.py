"""Turns the SCHP body-part network (MIT, github.com/GoGoDuck912/Self-Correction-Human-Parsing) from ONNX into Core ML.
Fails unless the Core ML graph's PyTorch twin gives the same labels as the original."""
import sys, collections, numpy as np, onnx, onnxruntime as ort

src, out = sys.argv[1], sys.argv[2]
m = onnx.load(src)
print("ops", dict(collections.Counter(n.op_type for n in m.graph.node)))
print("in", [(i.name, [d.dim_value or d.dim_param for d in i.type.tensor_type.shape.dim], i.type.tensor_type.elem_type) for i in m.graph.input])
print("out", [(o.name, [d.dim_value or d.dim_param for d in o.type.tensor_type.shape.dim], o.type.tensor_type.elem_type) for o in m.graph.output])
import torch, coremltools as ct
from onnx2torch import convert

net = convert(m).eval()
x = np.random.default_rng(0).normal(size=(1, 3, 512, 512)).astype(np.float32)
s = ort.InferenceSession(src, providers=["CPUExecutionProvider"])
want = s.run(None, {s.get_inputs()[0].name: x})[0]
with torch.no_grad():
    got = net(torch.from_numpy(x))
got = (got[0] if isinstance(got, (list, tuple)) else got).numpy()
same = (want.argmax(1) == got.argmax(1)).mean()
print("shape", want.shape, "labels that agree", same)
assert same > 0.98

class Whole(torch.nn.Module):
    """Takes a plain 0...1 RGB picture and returns one label per pixel."""
    def __init__(self, net):
        super().__init__(); self.net = net
        # The network was trained on blue first.
        self.register_buffer("mean", torch.tensor([0.406, 0.456, 0.485]).view(1, 3, 1, 1)); self.register_buffer("std", torch.tensor([0.225, 0.224, 0.229]).view(1, 3, 1, 1))
    def forward(self, rgb):
        y = self.net((rgb[:, [2, 1, 0]] - self.mean) / self.std)
        y = y[0] if isinstance(y, (list, tuple)) else y
        return torch.softmax(y, 1)

traced = torch.jit.trace(Whole(net).eval(), torch.rand(1, 3, 512, 512))
model = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=(1, 3, 512, 512), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="parts")], minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
import coremltools.optimize.coreml as cto
model = cto.palettize_weights(model, cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(nbits=8, mode="kmeans")))
model.short_description = "Splits a person into 18 parts. SCHP trained on ATR, MIT licence, Peike Li and others."
model.save(out)
