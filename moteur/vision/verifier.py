#!/usr/bin/env python3
"""Sur Mac : compare les modèles Apple aux modèles d'origine.   usage : verifier.py <modèles onnx> <modèles Apple> <image>"""
import json, sys, time
import numpy as np, onnxruntime as ort, coremltools as ct
from PIL import Image
import convertir
src, out, image = sys.argv[1:4]; ko = 0
im = Image.open(image).convert('RGB'); im = im.crop((0, 0, im.width, min(im.height, im.width * 3 // 2))); im.thumbnail((1024, 1024)); p = Image.new('RGB', (1024, 1024)); p.paste(im)
x = (np.asarray(p, 'f') / 255).transpose(2, 0, 1)[None]
b, s = ort.InferenceSession(src + '/detect.onnx').run(['blk', 'seg'], {'images': x})
for nom, u in (('processeur', ct.ComputeUnit.CPU_ONLY), ('tout', ct.ComputeUnit.ALL)):
    m = ct.models.MLModel(out + '/Detecteur.mlpackage', compute_units=u); m.predict({'images': x}); t = time.time(); r = m.predict({'images': x}); t = time.time() - t
    bons = b[0][:, 4] * b[0][:, 5:].max(1) > .2; e = np.abs(r['blocs'][0][bons] - b[0][bons]).max() if bons.any() else 0; f = np.abs(r['masque'] - s).mean()
    print(f'detecteur {nom} : {t * 1000:.0f} ms, {bons.sum()} blocs, écart {e:.2f} pixel, masque {f:.5f}'); ko |= u == ct.ComputeUnit.CPU_ONLY and (e > 3 or f > .01)
rec = ort.InferenceSession(src + '/rec.onnx'); cars = json.load(open(src + '/chars.json')); permis = [0] + [i + 1 for i, c in enumerate(cars) if c in set(convertir.UTILES)] + [len(cars) + 1]
for W in (320, 960):
    m = ct.models.MLModel(f'{out}/Lecteur{W}.mlpackage', compute_units=ct.ComputeUnit.CPU_ONLY); bon = tot = 0
    for y in range(0, 1000, 60):
        l = p.crop((100, y, 100 + W * 2 // 3, y + 32)).resize((W, 48)); v = (np.asarray(l, 'f')[:, :, ::-1] / 127.5 - 1).transpose(2, 0, 1)[None].copy()
        a = rec.run(None, {'x': v})[0][0][:, permis].argmax(1); bon += (a == np.asarray(m.predict({'x': v})['rang']).ravel()).sum(); tot += len(a)
    print(f'lecteur {W} : {bon}/{tot} pas identiques'); ko |= bon < tot * .97
sys.exit(int(ko))
