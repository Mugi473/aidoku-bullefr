#!/usr/bin/env python3
"""Convertit les deux modèles de lecture de BulleFR (ONNX) au format d'Apple, pour la puce IA.
usage : convertir.py <dossier des modèles> <dossier de sortie>      (pip : coremltools onnx onnxruntime)"""
import json, os, sys, tempfile
import numpy as np, onnx, onnxruntime as ort, coremltools as ct
from onnx import numpy_helper as nh, shape_inference
from coremltools.converters.mil import Builder as mb

UTILES = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!?.,'\"-:;()&%$#*/+~…’‘“”—–éèêÉ"  # même liste que vision.worker.mjs

def fige(chemin, forme):
    """Fixe la taille d'entrée et calcule d'avance tout ce qui est constant."""
    m = onnx.load(chemin); e = m.graph.input[0]
    noms = {i.name for i in m.graph.initializer}; entrees = [i for i in m.graph.input if i.name not in noms]
    del m.graph.input[:]; m.graph.input.extend(entrees); e = m.graph.input[0]
    for d, v in zip(e.type.tensor_type.shape.dim, forme): d.dim_value = v
    del m.graph.value_info[:]
    for o in m.graph.output: o.type.tensor_type.ClearField('shape')
    with tempfile.TemporaryDirectory() as t:
        a, b = t + '/a.onnx', t + '/b.onnx'; onnx.save(m, a)
        o = ort.SessionOptions(); o.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC; o.optimized_model_filepath = b; o.log_severity_level = 3
        ort.InferenceSession(a, o, providers=['CPUExecutionProvider']); m = onnx.load(b)
    return shape_inference.infer_shapes(m)

def corps(m, x, sorties):
    g = m.graph; V = {i.name: nh.to_array(i) for i in g.initializer}; V[g.input[0].name] = x
    K = lambda v: isinstance(v, np.ndarray)
    def A(n): return {a.name: onnx.helper.get_attribute_value(a) for a in n.attribute}
    f32 = lambda v: v.astype(np.float32) if K(v) and v.dtype in (np.float64, np.float32) else v
    def pads(a, rang=2): p = list(a.get('pads', [0] * 2 * rang)); return [p[0], p[2], p[1], p[3]]
    for n in g.node:
        a = A(n)
        if a.get('auto_pad', b'NOTSET') in (b'SAME_UPPER', b'SAME_LOWER'):
            k = a.get('kernel_shape') or list(V[n.input[1]].shape[2:]); assert a['auto_pad'] == b'SAME_UPPER' and a.get('dilations', [1, 1]) == [1, 1]
            tot = [max(0, (-(-L // S) - 1) * S + q - L) for L, S, q in zip(V[n.input[0]].shape[2:], a.get('strides', [1, 1]), k)]
            a['pads'] = [tot[0] // 2, tot[1] // 2, tot[0] - tot[0] // 2, tot[1] - tot[1] // 2]
        I = [f32(V[i]) if i else None for i in n.input]; t = n.op_type; nom = n.output[0].replace('/', '_')
        if t in ('Identity', 'Cast', 'Dropout'): r = I[0]
        elif t == 'Conv': r = mb.conv(x=I[0], weight=I[1], bias=I[2] if len(I) > 2 else None, strides=a.get('strides', [1, 1]), pad_type='custom', pad=pads(a), dilations=a.get('dilations', [1, 1]), groups=a.get('group', 1)) if len(I) > 2 else mb.conv(x=I[0], weight=I[1], strides=a.get('strides', [1, 1]), pad_type='custom', pad=pads(a), dilations=a.get('dilations', [1, 1]), groups=a.get('group', 1))
        elif t == 'ConvTranspose':
            assert not any(a.get('output_padding', [0])); k = dict(x=I[0], weight=I[1], strides=a['strides'], pad_type='custom', pad=pads(a), groups=a.get('group', 1))
            r = mb.conv_transpose(**k, bias=I[2]) if len(I) > 2 else mb.conv_transpose(**k)
        elif t == 'BatchNormalization': r = mb.batch_norm(x=I[0], gamma=I[1], beta=I[2], mean=I[3], variance=I[4], epsilon=float(a['epsilon']))
        elif t in ('Add', 'Sub', 'Mul', 'Div', 'Pow'): r = {'Add': mb.add, 'Sub': mb.sub, 'Mul': mb.mul, 'Div': mb.real_div, 'Pow': mb.pow}[t](x=I[0], y=I[1])
        elif t == 'Sigmoid': r = mb.sigmoid(x=I[0])
        elif t == 'HardSigmoid': r = mb.sigmoid_hard(x=I[0], alpha=float(a['alpha']), beta=float(a['beta']))
        elif t == 'Relu': r = mb.relu(x=I[0])
        elif t == 'LeakyRelu': r = mb.leaky_relu(x=I[0], alpha=float(a['alpha']))
        elif t == 'Sqrt': r = mb.sqrt(x=I[0])
        elif t == 'Erf': r = mb.erf(x=I[0])
        elif t == 'Softmax': r = mb.softmax(x=I[0], axis=a['axis'])
        elif t == 'MatMul': r = mb.matmul(x=I[0], y=I[1])
        elif t == 'Gemm': r = mb.add(x=mb.matmul(x=I[0], y=I[1], transpose_x=bool(a.get('transA')), transpose_y=bool(a.get('transB'))), y=I[2])
        elif t == 'Concat': r = mb.concat(values=I, axis=a['axis'])
        elif t == 'ReduceMean': r = mb.reduce_mean(x=I[0], axes=list(a['axes']), keep_dims=bool(a.get('keepdims', 1)))
        elif t == 'MaxPool':
            r = mb.max_pool(x=I[0], kernel_sizes=a['kernel_shape'], strides=a.get('strides', [1, 1]), pad_type='custom', pad=pads(a))
        elif t == 'AveragePool': r = mb.avg_pool(x=I[0], kernel_sizes=a['kernel_shape'], strides=a['strides'], pad_type='custom', pad=pads(a), exclude_padding_from_average=not a.get('count_include_pad', 0))
        elif t == 'Resize': s = I[2]; assert list(s[:2]) == [1, 1]; r = mb.upsample_nearest_neighbor(x=I[0], scale_factor_height=int(s[2]), scale_factor_width=int(s[3]))
        elif t == 'Reshape':
            s = [int(v) for v in I[1]]; s = [I[0].shape[i] if v == 0 else v for i, v in enumerate(s)]; r = mb.reshape(x=I[0], shape=s)
        elif t == 'Transpose': r = mb.transpose(x=I[0], perm=list(a['perm']))
        elif t in ('Squeeze', 'Unsqueeze'):
            ax = [int(v) for v in (a['axes'] if 'axes' in a else I[1])]; r = (mb.squeeze if t == 'Squeeze' else mb.expand_dims)(x=I[0], axes=ax)
        elif t == 'Slice':
            d, f, ax = I[1], I[2], I[3] if len(I) > 3 and I[3] is not None else range(len(I[1])); pas = I[4] if len(I) > 4 else [1] * len(d); k = len(I[0].shape)
            b, e, st, bm, em = [0] * k, [0] * k, [1] * k, [True] * k, [True] * k
            for D, F, X, P in zip(d, f, ax, pas):
                X = int(X) % k; b[X], bm[X], st[X] = int(D), False, int(P)
                if F < I[0].shape[X]: e[X], em[X] = int(F), False
            r = mb.slice_by_index(x=I[0], begin=b, end=e, stride=st, begin_mask=bm, end_mask=em)
        elif t == 'Constant': r = nh.to_array(a['value'])
        else: raise SystemExit('opération inconnue : ' + t)
        V[n.output[0]] = r
    return [V[s] for s in sorties]

def ecrit(prog, chemin):
    m = ct.convert(prog, convert_to='mlprogram', minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16, skip_model_load=True, compute_units=ct.ComputeUnit.ALL)
    m.save(chemin); print(chemin, sum(os.path.getsize(os.path.join(d, f)) for d, _, l in os.walk(chemin) for f in l) // 1000, 'ko')

def detecteur(src, out):
    m = fige(src, (1, 3, 1024, 1024))
    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 1024, 1024))], opset_version=ct.target.iOS17)
    def prog(images):
        blk, seg = corps(m, images, ['blk', 'seg'])
        return mb.identity(x=blk, name='blocs'), mb.identity(x=seg, name='masque')
    ecrit(prog, out + '/Detecteur.mlpackage')

def lecteur(src, cars, out, largeurs=(320, 960)):
    cars = json.load(open(cars)); permis = [0] + [i + 1 for i, c in enumerate(cars) if c in set(UTILES)] + [len(cars) + 1]
    for W in largeurs:
        m = fige(src, (1, 3, 48, W)); s = m.graph.output[0].name
        @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 48, W))], opset_version=ct.target.iOS17)
        def prog(x):
            p, = corps(m, x, [s]); q = mb.gather(x=p, indices=np.array(permis, np.int32), axis=2)
            return mb.cast(x=mb.reduce_argmax(x=q, axis=2, keep_dims=False), dtype='fp32', name='rang'), mb.reduce_max(x=q, axes=[2], keep_dims=False, name='confiance'), mb.reduce_max(x=p, axes=[2], keep_dims=False, name='maximum')
        ecrit(prog, f'{out}/Lecteur{W}.mlpackage')

if __name__ == '__main__':
    d, o = sys.argv[1:3]; os.makedirs(o, exist_ok=True); detecteur(d + '/detect.onnx', o); lecteur(d + '/rec.onnx', d + '/chars.json', o)
