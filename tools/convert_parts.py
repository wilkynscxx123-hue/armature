"""Turns the SCHP body-part network (MIT, github.com/GoGoDuck912/Self-Correction-Human-Parsing) from ONNX into Core ML.
Fails unless the Core ML graph's PyTorch twin gives the same labels as the original."""
import sys, collections, numpy as np, onnx, onnxruntime as ort

src, out = sys.argv[1], sys.argv[2]
m = onnx.load(src)
print("ops", dict(collections.Counter(n.op_type for n in m.graph.node)))
print("in", [(i.name, [d.dim_value or d.dim_param for d in i.type.tensor_type.shape.dim], i.type.tensor_type.elem_type) for i in m.graph.input])
print("out", [(o.name, [d.dim_value or d.dim_param for d in o.type.tensor_type.shape.dim], o.type.tensor_type.elem_type) for o in m.graph.output])
import torch, coremltools as ct
from onnx import numpy_helper, helper
import torch.nn.functional as F
from onnxsim import simplify


def unquantise(model):
    """The file stores 8-bit weights and rounds values between layers. Core ML does its own compression, so plain numbers go back in."""
    g = model.graph
    init = {i.name: numpy_helper.to_array(i) for i in g.initializer}
    rename, keep, new = {}, [], []
    for n in g.node:
        if n.op_type == "DequantizeLinear" and n.input[0] in init:
            q, scale = init[n.input[0]], init[n.input[1]]
            zero = init[n.input[2]] if len(n.input) > 2 and n.input[2] else np.zeros_like(scale, dtype=q.dtype)
            axis = next((a.i for a in n.attribute if a.name == "axis"), 1)
            if scale.ndim == 1 and scale.size > 1:
                shape = [1] * q.ndim; shape[axis] = -1
                scale, zero = scale.reshape(shape), zero.reshape(shape)
            v = ((q.astype(np.int64) - zero.astype(np.int64)) * scale.astype(np.float64)).astype(np.float32)
            new.append(numpy_helper.from_array(v.reshape(q.shape), n.output[0]))
        elif n.op_type == "QuantizeLinear" and len(n.input) > 2 and np.all(init[n.input[2]] == np.iinfo(init[n.input[2]].dtype).min):
            # Rounding to numbers that start at zero also cut off everything below it: that was the network's ReLU.
            keep.append(helper.make_node("Relu", [n.input[0]], [n.output[0]]))
        elif n.op_type in ("QuantizeLinear", "DequantizeLinear"):
            rename[n.output[0]] = n.input[0]
        else:
            keep.append(n)
    def root(x):
        while x in rename: x = rename[x]
        return x
    for n in keep:
        for i, x in enumerate(n.input): n.input[i] = root(x)
    outs = {o.name for o in g.output}
    for o in outs & set(rename):
        keep.append(helper.make_node("Identity", [root(o)], [o]))
    del g.node[:]; g.node.extend(keep)
    g.initializer.extend(new)
    return model


plain, ok = simplify(unquantise(onnx.load(src)), overwrite_input_shapes={m.graph.input[0].name: [1, 3, 512, 512]})
assert ok
print("after", dict(collections.Counter(n.op_type for n in plain.graph.node)))


class Replay(torch.nn.Module):
    """Runs the graph's own operations, one by one. The network needs only the few below."""
    def __init__(self, g):
        super().__init__()
        self.g, self.names = g, {}
        for k, i in enumerate(g.initializer):
            self.register_buffer(f"c{k}", torch.from_numpy(numpy_helper.to_array(i).copy())); self.names[i.name] = f"c{k}"
        self.numbers = {i.name: numpy_helper.to_array(i) for i in g.initializer}
        # Uneven average pooling was exported as indexing in six dimensions, which Core ML refuses. It is two small matrix products.
        made = {o: n for n in g.node for o in n.output}
        source = next(n for n in g.node if n.op_type == "Transpose" and any(q.op_type == "GatherND" and self.back(q.input[0], made) is n for q in g.node)).input[0]
        self.pool = {next(n for n in g.node if n.op_type == "Div").output[0]: 3, next(n for n in g.node if n.op_type == "ReduceMean" and not next((a.i for a in n.attribute if a.name == "keepdims"), 1)).output[0]: 6}
        self.source = source
        for k in self.pool.values():
            w = torch.zeros(k, 32)
            for i in range(k):
                a, b = i * 32 // k, -(-(i + 1) * 32 // k); w[i, a:b] = 1 / (b - a)
            self.register_buffer(f"pool{k}", w)
        need, todo = set(), [g.output[0].name]
        while todo:
            o = todo.pop()
            if o not in made or o in need: continue
            need.add(o); todo += [source] if o in self.pool else [x for x in made[o].input if x]
        self.nodes = [n for n in g.node if n.output[0] in need]
        print("nodes", len(g.node), "->", len(self.nodes), "pooling", self.pool)
        odd = [n for n in g.node if n.op_type in ("Gather", "GatherND", "Where", "Resize", "ReduceMean", "Transpose", "Div", "Concat")]
        seen = collections.Counter()
        for n in odd:
            seen[n.op_type] += 1
            if seen[n.op_type] <= 2: print("node", n.op_type, {a.name: helper.get_attribute_value(a) for a in n.attribute}, [(x[-30:], self.numbers[x].shape, self.numbers[x].ravel()[:6].tolist()) if x in self.numbers else x[-30:] for x in n.input])
    @staticmethod
    def back(x, made):
        n = made.get(x)
        while n is not None and n.op_type in ("Relu", "Identity"): n = made.get(n.input[0])
        return n
    def forward(self, x):
        v = {self.g.input[0].name: x}
        get = lambda n: v[n] if n in v else getattr(self, self.names[n])
        for n in self.nodes:
            if n.output[0] in self.pool:
                w = getattr(self, f"pool{self.pool[n.output[0]]}"); v[n.output[0]] = torch.matmul(torch.matmul(w, v[self.source]), w.t()); continue
            a = {q.name: helper.get_attribute_value(q) for q in n.attribute}
            i, op = [get(q) if q else None for q in n.input], n.op_type
            def pads(t, value=0.0):
                p = a.get("pads", [0, 0, 0, 0])
                return F.pad(t, (p[1], p[3], p[0], p[2]), value=value) if any(p) else t
            if op == "Conv":
                p = a.get("pads", [0, 0, 0, 0]); even = p[:2] == p[2:]
                y = F.conv2d(i[0] if even else pads(i[0]), i[1], i[2] if len(i) > 2 else None, a.get("strides", [1, 1]), p[:2] if even else 0, a.get("dilations", [1, 1]), a.get("group", 1))
            elif op == "MaxPool":
                p = a.get("pads", [0, 0, 0, 0]); assert p[:2] == p[2:]
                y = F.max_pool2d(i[0], a["kernel_shape"], a.get("strides", [1, 1]), p[:2], ceil_mode=bool(a.get("ceil_mode", 0)))
            elif op == "AveragePool": assert not any(a.get("pads", [0])); y = F.avg_pool2d(i[0], a["kernel_shape"], a.get("strides", [1, 1]))
            elif op == "Add": y = i[0] + i[1]
            elif op == "Div": y = i[0] / i[1]
            elif op == "LeakyRelu": y = F.leaky_relu(i[0], a.get("alpha", 0.01))
            elif op == "Concat": y = torch.cat(i, a["axis"])
            elif op == "Transpose": y = i[0].permute(*a["perm"])
            elif op == "Identity": y = i[0]
            elif op == "Relu": y = F.relu(i[0])
            elif op == "Where": y = torch.where(i[0].bool(), i[1], i[2])
            elif op == "ReduceMean":
                axes = a.get("axes") or self.numbers[n.input[1]].tolist(); y = i[0].mean(axes, keepdim=bool(a.get("keepdims", 1)))
            elif op == "Resize":
                assert a.get("mode", b"nearest") == b"linear", a
                if len(n.input) > 3 and n.input[3]: size = [int(q) for q in self.numbers[n.input[3]]][-2:]
                else: size = [int(round(d * float(k))) for d, k in zip(i[0].shape[-2:], self.numbers[n.input[2]][-2:])]
                y = F.interpolate(i[0], size=size, mode="bilinear", align_corners=a.get("coordinate_transformation_mode", b"half_pixel") == b"align_corners")
            elif op == "Gather":
                k = self.numbers[n.input[1]]; d = a.get("axis", 0)
                y = i[0].select(d, int(k)) if k.ndim == 0 else torch.index_select(i[0], d, torch.from_numpy(k.ravel().astype(np.int64) % i[0].shape[d]))
                if k.ndim > 1: y = y.reshape(*i[0].shape[:d], *k.shape, *i[0].shape[d + 1:])
            elif op == "GatherND": assert not a.get("batch_dims", 0); k = torch.from_numpy(self.numbers[n.input[1]].astype(np.int64)); y = i[0][tuple(k.unbind(-1))]
            else: raise NotImplementedError(op)
            v[n.output[0]] = y
        return v[self.g.output[0].name]


net = Replay(plain.graph).eval()
from skimage import data, transform
photo = transform.resize(data.astronaut(), (512, 512), anti_aliasing=True).astype(np.float32)
bgr = (photo[..., ::-1] - np.array([0.406, 0.456, 0.485], np.float32)) / np.array([0.225, 0.224, 0.229], np.float32)
rgb = (photo - np.array([0.485, 0.456, 0.406], np.float32)) / np.array([0.229, 0.224, 0.225], np.float32)
s = ort.InferenceSession(src, providers=["CPUExecutionProvider"])
name = s.get_inputs()[0].name
NAMES = "background hat hair sunglasses upper skirt pants dress belt leftshoe rightshoe face leftleg rightleg leftarm rightarm bag scarf".split()
for title, x in (("blue first", bgr), ("red first", rgb)):
    x = np.ascontiguousarray(x.transpose(2, 0, 1)[None].astype(np.float32))
    want = s.run(None, {name: x})[0]
    with torch.no_grad(): got = net(torch.from_numpy(x))
    got = (got[0] if isinstance(got, (list, tuple)) else got).numpy()
    lab = want.argmax(1)[0]; same = (lab == got.argmax(1)[0]).mean()
    c = np.bincount(lab.ravel(), minlength=18)
    print("result", title, "agree", round(float(same), 4), {NAMES[i]: int(n) for i, n in enumerate(c) if n > 200}, "sure", round(float(torch.softmax(torch.from_numpy(want), 1).max(1)[0].mean()), 4))
    assert same > 0.97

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
