

// --- Yomibulle : pont entre le lecteur (Swift) et le moteur. Ajouté à la fin de app.mjs, il voit donc tout ce qui précède.
const LK = new Map(); let serieOK;
const seriesReady = () => serieOK ??= api('api/series', 'GET').then(r => { if (!Object.keys(series).length) series = r; }).catch(() => {});
const lkSign = (serie, local, mode) => { const c = { serie }, m = local ? '' : conf.model; return hash(JSON.stringify(['forme2', ...(mode === 'w' ? ['w'] : []), m, m ? conf.style ?? 'libre' : '', termsOf(c), m ? sheet(c) : 0, series[skey(serie)]?.font || ''])); };
const lkClosed = () => { document.body.classList.remove('lecteur'); native({ cmd: 'ferme' }); };
const lkWait = async () => { for (let i = 0; busy && i < 1200; i++) await new Promise(r => setTimeout(r, 100)); if (busy) throw { kind: 'occupe', msg: 'Le moteur est déjà occupé.' }; };
$('#dlg').addEventListener('close', () => { if (document.body.classList.contains('lecteur')) lkClosed(); });
// --- Dialogues de la page : une seule page ouverte à la fois
let LP = null;
const lkChap = o => { const k = o.serie + '\u0001' + o.chap; let c = LK.get(k); if (!c) { LK.set(k, c = { serie: o.serie, chap: o.chap, mode: o.mode, notes: '', pages: [] }); if (LK.size > 4) LK.delete(LK.keys().next().value); } c.mode = o.mode; return c; };
const lkPut = (c, p) => { c.pages = [...c.pages.filter(q => q.i !== p.i), p].sort((a, b) => a.i - b.i); };
const lkBlob = async o => (await fetch('data:' + o.type + ';base64,' + o.b64)).blob();
const lkPack = async p => JSON.stringify({ engine: p.engine || '', h: p.h, bords: p.bords, bubbles: await Promise.all(p.bubbles.map(async b => ({ ...b, patch: await b64(b.patch) }))) });
const lkUnpack = l => Promise.all(l.map(async b => ({ ...b, patch: await (await fetch(b.patch)).blob() })));
const lkImage = async p => { if (p.w * p.h > 7e6) return lkSlices(p);  const cv = document.createElement('canvas'); await render(p, cv, true); const b = await new Promise(r => cv.toBlob(r, 'image/jpeg', .92)); cv.width = cv.height = 0; if (!b) throw Error('image trop grande'); return { b64: (await b64(b)).split(',')[1] }; };
const lkView = p => ({ service: p.engine ? LABEL[p.engine] || p.engine : 'le moteur hors ligne', enligne: !!conf.model, w: p.w, h: p.h, polices: Object.entries(FONTS).map(([id, f]) => [id, f.label]),
  bulles: p.bubbles.map(b => ({ en: b.en, fr: b.fr, police: b.fsel || '', reconnue: FONTS[fontOf({ ...b, fsel: '' }, p.ch)[0]].label, ital: !!b.ital, petit: !!b.tight, alerte: issues(b, p.ch).join(' '), boite: [b.x, b.y, b.w, b.h] })) });
const lkOut = async (p, msg) => { const img = await lkImage(p); return { ...img, bulles: await lkPack(p), vue: lkView(p), msg: msg || '' }; };
const lkTry = async f => { try { return await f(); } catch (e) { return { err: e?.msg || e?.message || String(e), kind: e?.kind || 'autre' }; } };
// --- Webtoon : le chapitre est un long ruban coupé en images, parfois au milieu d'une bulle
const lkShift = (b, y) => ({ ...b, py: b.py + y, y: b.y + y, oy: b.oy + y, f: b.f ? { ...b.f, y: b.f.y + y, by: b.f.by + y, cy: b.f.cy + y } : b.f });
const lkFlat = (im, y, h) => { const w = 96, n = Math.max(1, Math.min(2000, Math.round(h * w / im.width))), g = new OffscreenCanvas(w, n).getContext('2d', { willReadFrequently: true }); g.fillStyle = '#fff'; g.fillRect(0, 0, w, n); g.drawImage(im, 0, y, im.width, h, 0, 0, w, n); const d = g.getImageData(0, 0, w, n).data; for (let c = 0; c < 3; c++) { let lo = 255, hi = 0; for (let i = c; i < d.length; i += 4) { if (d[i] < lo) lo = d[i]; if (d[i] > hi) hi = d[i]; } if (hi - lo > 24) return false; } return true; };
const lkPiece = (w, l) => { const c = new OffscreenCanvas(w, l.reduce((a, x) => a + x[2], 0)), g = c.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, w, c.height); let y = 0; for (const [im, sy, h] of l) { g.drawImage(im, 0, sy, w, h, 0, y, w, h); y += h; } return c.transferToImageBitmap(); };
const lkOver = (a, b) => { const w = Math.min(a.px + a.patch.width, b.px + b.patch.width) - Math.max(a.px, b.px), h = Math.min(a.py + a.patch.height, b.py + b.patch.height) - Math.max(a.py, b.py); return w > 0 && h > 0 ? w * h / Math.min(a.patch.width * a.patch.height, b.patch.width * b.patch.height) : 0; };
async function lkRead(p, cur, o) { try {
  const W = cur.width, H = p.h = cur.height, see = async (bm, y) => (await vision.call({ bitmap: bm }, [bm])).map(r => lkShift(r, y)), seam = []; p.w = W; p.bords = [false, false]; p.greffes = [];
  for (const [d, q] of [[-1, o.avant], [1, o.apres]]) { if (!q) continue; const im = await createImageBitmap(await lkBlob(q)); try { if (im.width !== W) continue; const k = d < 0 ? 0 : 1, j = q.bulles && JSON.parse(q.bulles);
      // l'image voisine est déjà traduite : même bulle, même texte
      if (j?.bords?.[1 - k] && j.h === im.height) p.greffes.push(...(await lkUnpack(j.bubbles.filter(b => b.bord === -d))).map(b => ({ ...lkShift(b, d < 0 ? -im.height : H), bord: d })));
      else { const [A, B] = d < 0 ? [im, cur] : [cur, im], a = Math.min(A.height, W * .7 | 0), b = Math.min(B.height, W * .7 | 0), s = d < 0 ? 0 : H; if (!lkFlat(A, A.height - 6, 6) || !lkFlat(B, 0, 6)) for (const r of await see(lkPiece(W, [[A, A.height - a, a], [B, 0, b]]), s - a)) if (r.py < s - 3 && r.py + r.patch.height > s + 3) seam.push({ ...r, bord: d }); }
      p.bords[k] = true; } finally { im.close(); } }
  // image très haute : lue par fenêtres qui se recouvrent, chaque bulle étant prise là où elle est entière
  const V = Math.floor(Math.min(W * 3, 8e6 / W)), ov = Math.floor(Math.min(W * .7, V * .4)), t = []; if (H <= V * 1.15) t.push([0, H]); else for (let y = 0; ; y += V - ov) { const a = Math.min(y, H - V); t.push([a, a + V]); if (a + V >= H) break; }
  const got = []; for (let i = 0; i < t.length; i++) { let [a, z] = t[i]; if (lkFlat(cur, a, z - a)) continue; const lo = i ? (t[i - 1][1] + a) / 2 - W * .04 : -1e9, hi = i < t.length - 1 ? (z + t[i + 1][0]) / 2 + W * .04 : 1e9;
    const u = Math.max(40, W / 8 | 0), m = W * 1.45 + u; while (z - a > m && lkFlat(cur, a, 2 * u)) a += u; while (z - a > m && lkFlat(cur, z - 2 * u, 2 * u)) z -= u; // le vide autour des cases ne coûte rien
    for (const r of await see(lkPiece(W, [[cur, a, z - a]]), a)) { const c = r.py + r.patch.height / 2; if (c >= lo && c < hi && !got.some(x => lkOver(x, r) > .45)) got.push(r); } }
  const old = await Promise.all(p.greffes.map(async b => { const m = await createImageBitmap(b.patch), r = { px: b.px, py: b.py, patch: { width: m.width, height: m.height } }; m.close(); return r; }));
  return [...got.filter(r => ![...seam, ...old].some(x => lkOver(x, r) > .2)), ...seam];
} finally { cur.close(); } }
// Page trop grande pour un seul dessin : rendue en tranches, recollées par l'app
async function lkSlices(p) { const im = await createImageBitmap(p.blob), out = [], n = 3000; p.w = im.width; p.h = im.height; const q = await Promise.all(p.bubbles.map(b => createImageBitmap(b.patch)));
  for (let y = 0; y < p.h; y += n) { const cv = document.createElement('canvas'), h = Math.min(n, p.h - y), g = cv.getContext('2d'); cv.width = p.w; cv.height = h; g.fillStyle = '#fff'; g.fillRect(0, 0, p.w, h); g.translate(0, -y); g.drawImage(im, 0, y, p.w, h, 0, y, p.w, h);
    p.bubbles.forEach((b, i) => { if (b.py < y + h && b.py + q[i].height > y) g.drawImage(q[i], b.px, b.py); }); for (const b of p.bubbles) if (b.y - b.h < y + h && b.y + b.h * 2 > y) drawText(g, p, b);
    const b = await new Promise(r => cv.toBlob(r, 'image/jpeg', .94)); cv.width = cv.height = 0; if (!b) throw Error('image trop grande'); out.push((await b64(b)).split(',')[1]); } im.close(); q.forEach(x => x.close()); return { tranches: out, w: p.w, h: p.h }; }
window.lecteur = {
  async page(o) { return lkTry(async () => { await this.pret(); await fontsOK; await loadWords().catch(() => {}); const c = lkChap(o), q = o.bulles ? JSON.parse(o.bulles) : { engine: '', bubbles: [] };
    const p = { blob: await lkBlob(o), st: 'ok', ch: c, i: o.i, engine: q.engine, bords: q.bords, bubbles: await lkUnpack(q.bubbles) }; const b = await createImageBitmap(p.blob); p.w = b.width; p.h = b.height; b.close(); lkPut(c, p); fit(p); LP = p; return { vue: lkView(p) }; }); },
  async agir(o) { return lkTry(async () => { const p = LP; if (!p) throw { kind: 'page', msg: 'La page n\'est plus ouverte.' }; const b = p.bubbles[o.k]; let msg = '';
    const learn = t => { if (p.engine && t.trim()) remember(memKey(p.engine, p.ch)(b.en), t.trim()); }, online = async f => { if (conf.model && !keys[prov()]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[prov()]}.` }; await lkWait(); busy = true; claudeOff = relay = null; p.warn = ''; try { await engines(); return await f(); } finally { busy = fresh = false; } }, why = () => claudeOff ? claudeOff.msg + ' Traduit hors ligne.' : relay ? `${relay.msg} Traduit avec ${LABEL[relay.model]}.` : p.warn || '';
    switch (o.op) {
      case 'fr': b.fr = o.v; b.ed = true; learn(o.v); break;
      case 'en': b.en = o.v; break;
      case 'moins': b.k = Math.max(.4, b.k * .9); break;
      case 'plus': b.k = Math.min(3, b.k * 1.1); break;
      case 'police': b.fsel = o.v; break;
      case 'italique': b.ital = b.ital ? 0 : 1; break;
      case 'original': p.bubbles.splice(o.k, 1); break;
      case 'vu': b.vu = true; break;
      case 'retraduire': { const t = await online(() => { fresh = true; return translate(p, p.bubbles.map(x => x.en), [o.k]); }); b.fr = t.fr[o.k]; b.ed = false; b.vu = false; msg = why(); break; }
      case 'versions': return { versions: await online(() => variants(p, b)) };
      case 'ajouter': { const l = await online(async () => { const bm = await createImageBitmap(p.blob), res = await vision.call({ bitmap: bm, region: o.v }, [bm]); return res.length ? addManual(p, res) : []; }); if (!l.length) throw { kind: 'vide', msg: 'Aucun texte lisible à cet endroit.' }; p.bubbles.push(...l); msg = why(); break; }
      default: throw Error('commande inconnue'); }
    return lkOut(p, msg); }); },
  // Une bulle à cheval sur deux images a changé dans la voisine : on la reprend telle quelle ici. o.d : -1 si la voisine est au-dessus, 1 si elle est en dessous.
  async greffe(o) { return lkTry(async () => { await this.pret(); await fontsOK; const own = JSON.parse(o.bulles), src = JSON.parse(o.source), k = b => JSON.stringify([b.en, b.fr, b.k, b.fsel, b.ital, Math.round(b.py)]);
    const come = src.bubbles.filter(b => b.bord === -o.d).map(b => ({ ...lkShift(b, o.d < 0 ? -src.h : own.h), bord: o.d })), had = own.bubbles.filter(b => b.bord === o.d);
    if (!own.h || !src.h || come.map(k).join() === had.map(k).join()) return { meme: true };
    const c = lkChap(o), p = { blob: await lkBlob(o), ch: c, i: o.i, w: 0, h: own.h, engine: own.engine, bords: own.bords }, b = await createImageBitmap(p.blob); p.w = b.width; p.h = b.height; b.close(); if (p.h !== own.h) return { meme: true };
    p.bubbles = order(await lkUnpack([...own.bubbles.filter(b => b.bord !== o.d), ...come]), p, p.w * 1.45); return { ...await lkImage(p), bulles: await lkPack(p) }; }); },
  async fermerPage() { if (LP) { LP.blob = null; for (const b of LP.bubbles) b.patch = null; LP = null; } return true; },
  async pret() { await confOK; await seriesReady(); await memOK; return true; },
  // État des réglages, pour l'écran de l'app
  async etat() { await this.pret(); const l = [{ id: '', nom: 'Hors ligne, gratuit', service: '', cle: true }, ...Object.keys(LABEL).filter(m => models[m] && models[m].provider !== 'local').map(m => ({ id: m, nom: LABEL[m], service: NAME[models[m].provider], cle: !!keys[models[m].provider] }))]; return { traducteurs: l, choisi: conf.model }; },
  async choisir(m) { await this.pret(); if (m && !keys[models[m]?.provider]) return false; conf.model = $('#eng').value = m; await saveConf(); return true; },
  async signature(o) { await this.pret(); return lkSign(o.serie, o.local, o.mode); },
  // Traduit une page et renvoie l'image finie. Ne lève jamais d'exception : les erreurs reviennent en clair.
  async traduire(o) { let c, p, had;
    try { await this.pret(); await lkWait(); await fontsOK;
      if (!o.local && conf.model && !keys[prov()]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[prov()]}.` };
      c = lkChap(o); had = c.pages; p = { blob: await lkBlob(o), st: '', bubbles: [], ch: c, i: o.i }; lkPut(c, p); if (o.mode === 'w') p.lire = b => lkRead(p, b, o);
      const sig = lkSign(o.serie, o.local, o.mode), m = conf.model; if (o.local) conf.model = ''; fresh = !!o.refaire;
      try { await translateLive(p, true); } finally { fresh = false; if (o.local) conf.model = m; }
      if (p.greffes?.length) p.bubbles = order([...p.bubbles, ...p.greffes], p, p.w * 1.45); delete p.greffes; delete p.lire;
      if (!p.bubbles.length) { c.pages = c.pages.filter(q => q !== p); return { sig, n: 0 }; }
      p.engine = o.local || !p.warn ? (o.local ? '' : conf.model) : ''; const img = await lkImage(p), bulles = await lkPack(p);
      if (p !== LP) { p.blob = null; for (const q of p.bubbles) q.patch = null; } if (o.i === o.total) keepStory(c);
      return { sig, n: p.bubbles.length, sure: !p.warn, fr: o.texte ? p.bubbles.map(x => [x.en, x.fr]) : undefined, ...img, bulles };
    } catch (e) { if (c && had) c.pages = had; return { err: e?.msg || e?.message || String(e), kind: e?.kind || claudeOff?.kind || 'autre' }; } },
  // Ouvre une fenêtre de réglages de BulleFR en plein écran
  async ouvrir(q, serie, code) { await this.pret(); await lkWait(); const d = $('#dlg'); if (d.open) { document.body.classList.remove('lecteur'); d.close(); await new Promise(r => setTimeout(r, 60)); } document.body.classList.add('lecteur'); const c = { serie, chap: '', pages: [] };
    const open = chapters.length; if (serie) for (const x of LK.values()) if (x.serie === serie) chapters.push(x); d.addEventListener('close', () => { chapters.length = open; }, { once: true });
    if (q === 'cles') keyDlg(); if (q === 'lexique') lexDlg(c); if (q === 'persos') castDlg(c);
    for (const e of d.querySelectorAll('p.dim')) if (e.textContent.startsWith('Les pages déjà traduites')) e.textContent = 'Les pages déjà traduites de cette série seront refaites.';
    if (q === 'pc') { await pcDlg(code); const l = d.querySelectorAll('ol li'); if (l.length > 1) l[1].textContent = 'Ferme cette fenêtre, puis touche « Scanner le code du PC ».'; } return true; },
  fermer() { const d = $('#dlg'); if (d.open) d.close(); return true; } };
