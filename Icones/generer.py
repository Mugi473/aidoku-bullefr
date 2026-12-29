#!/usr/bin/env python3
"""Fabrique les icônes de Yomibulle (claire, sombre, teintée) et leurs aperçus. Demande rsvg-convert et Pillow."""
import io, json, os, subprocess
from PIL import Image, ImageOps
ICI = os.path.dirname(os.path.abspath(__file__)); CAT = os.path.join(ICI, '../Aidoku/App/Resources/Assets.xcassets')
def rendu(svg, n=1024):
    r = subprocess.run(['rsvg-convert', '-w', str(n)], input=svg.encode(), capture_output=True, check=True).stdout
    return Image.open(io.BytesIO(r)).convert('RGB')
def change(s, paires):
    for a, b in paires:
        assert a in s, a
        s = s.replace(a, b)
    return s
lit = lambda n: open(os.path.join(ICI, n + '.svg')).read()
def ecrit(d, images, contenu):
    d = os.path.join(CAT, d); os.makedirs(d, exist_ok=True)
    for f in os.listdir(d): os.remove(os.path.join(d, f))
    for n, i in images.items(): i.save(os.path.join(d, n), optimize=True)
    json.dump({'images': contenu, 'info': {'author': 'xcode', 'version': 1}}, open(os.path.join(d, 'Contents.json'), 'w'), indent=2)
def icone(nom, apercu, claire, sombre, teintee):
    base = {'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}; ap = lambda v: {'appearances': [{'appearance': 'luminosity', 'value': v}]}
    ecrit(nom + '.appiconset', {'claire.png': claire, 'sombre.png': sombre, 'teintee.png': teintee},
          [{'filename': 'claire.png', **base}, {'filename': 'sombre.png', **base, **ap('dark')}, {'filename': 'teintee.png', **base, **ap('tinted')}])
    ecrit(apercu + '.imageset', {'apercu.png': claire.resize((264, 264), Image.LANCZOS)}, [{'filename': 'apercu.png', 'idiom': 'universal', 'scale': '3x'}])
gris = lambda i: ImageOps.grayscale(i)
p = lit('planche')
nuit = change(p, [('stop-color="#FFF8EA"', 'stop-color="#1C2342"'), ('stop-color="#F3E3C6"', 'stop-color="#0B0F22"'), ('stop-color="#23305E"', 'stop-color="#FFF8EA"'), ('stop-color="#141B3C"', 'stop-color="#EBD9B8"')])
noir = change(p, [('stop-color="#FFF8EA"', 'stop-color="#000"'), ('stop-color="#F3E3C6"', 'stop-color="#000"'), ('stop-color="#23305E"', 'stop-color="#fff"'), ('stop-color="#141B3C"', 'stop-color="#e6e6e6"'),
    ('stop-color="#FFB703"', 'stop-color="#ccc"'), ('stop-color="#FF8A1F"', 'stop-color="#b0b0b0"'), ('stop-color="#19B8A6"', 'stop-color="#8a8a8a"'), ('stop-color="#0B8C8C"', 'stop-color="#777"'), ('fill="#065B63"', 'fill="#333"')])
icone('AppIcon', 'IconePlanche', rendu(p), rendu(nuit), gris(rendu(noir)))
l = lit('livre')
fond = [('stop-color="#5B3DF0"', 'stop-color="#2A1C78"'), ('stop-color="#3A1FB0"', 'stop-color="#1A1050"'), ('stop-color="#1C0E5C"', 'stop-color="#0B0628"'), ('stop-opacity=".75"', 'stop-opacity=".35"')]
vide = [('stop-color="#5B3DF0"', 'stop-color="#000"'), ('stop-color="#3A1FB0"', 'stop-color="#000"'), ('stop-color="#1C0E5C"', 'stop-color="#000"'), ('stop-opacity=".75"', 'stop-opacity="0"'), ('stroke="#3A1FB0"', 'stroke="#222"'),
    ('stop-color="#F2A93B"', 'stop-color="#8c8c8c"'), ('stop-color="#FFC857"', 'stop-color="#a8a8a8"'), ('stop-color="#FFD97A"', 'stop-color="#b8b8b8"')]
icone('AppIconLivre', 'IconeLivre', rendu(l), rendu(change(l, fond)), gris(rendu(change(l, vide))))
u = rendu(lit('lune'))
sombre = change(lit('lune'), [('stop-color="#1B1547"', 'stop-color="#0A0822"'), ('stop-color="#6B2C82"', 'stop-color="#3A1650"'), ('stop-color="#F0628A"', 'stop-color="#A83A66"'), ('stop-color="#FFB27A"', 'stop-color="#C2714E"')])
teinte = change(lit('lune'), [('stop-color="#1B1547"', 'stop-color="#000"'), ('stop-color="#6B2C82"', 'stop-color="#0c0c0c"'), ('stop-color="#F0628A"', 'stop-color="#2c2c2c"'), ('stop-color="#FFB27A"', 'stop-color="#444"'), ('stop-opacity=".55"', 'stop-opacity=".25"')])
icone('AppIconLune', 'IconeLune', u, rendu(sombre), gris(rendu(teinte)))
