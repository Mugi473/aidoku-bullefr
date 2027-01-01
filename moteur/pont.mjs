

// --- Yomibulle : pont entre le lecteur (Swift) et le moteur. Ajouté à la fin de app.mjs, il voit donc tout ce qui précède.
const LK = new Map(); let serieOK;
const seriesReady = () => serieOK ??= api('api/series', 'GET').then(r => { if (!Object.keys(series).length) series = r; }).catch(() => {});
// Traducteur d'une demande : celui des réglages, ou le relais imposé par l'app quand il ne répond pas
let lkVrai = null, lkGarde = false; const lkMod = o => o.modele ?? lkVrai ?? conf.model;
const lkSign = (serie, m, mode) => { const c = { serie }, v = m && viteOn(m) ? ['v'] : []; return hash(JSON.stringify(['forme2', ...(mode === 'w' ? ['w'] : []), ...v, m, m ? conf.style ?? 'libre' : '', termsOf(c), m ? sheet(c) : 0, series[skey(serie)]?.font || ''])); };
// Règles de style envoyées à DeepL avec le texte, si l'app le demande. Les pages déjà faites restent bonnes : les refaire coûterait du crédit
let lkRegles = false, lkPlus = null; const lkApi = api, lkIA = m => !!m && !brute(m);
api = (path, method, body) => { if (path === 'api/translate') { const q = JSON.parse(body); if (q.model === 'deepl') body = JSON.stringify({ ...q, consignes: lkRegles ? REGLES : undefined }); }
  // hors lecture : résumé des chapitres d'avant et corrections faites à la main
  if (lkPlus && path === 'api/translate') { const q = JSON.parse(body); if (lkIA(q.model)) body = JSON.stringify({ ...q, ...lkPlus }); } return lkApi(path, method, body); };
// --- Mémoire de l'histoire, relecture et textes de la fiche
const lkHist = (serie, chap, avec) => { const l = series[skey(serie)]?.histoire || {}, k = Object.keys(l).filter(k => { const n = coll.compare(k, chap); return n < 0 || (avec && !n); }).sort(coll.compare).at(-1); return k ? { chap: k, ...l[k] } : null; };
const lkCorr = serie => (series[skey(serie)]?.corr || []);
const lkNote = (serie, en, avant, fr) => { if (!serie || !fr.trim() || !avant?.trim() || norm(avant) === norm(fr)) return; const S = sget(serie), old = (S.corr || []).find(x => x.en === en); S.corr = [...(S.corr || []).filter(x => x.en !== en), { en, avant: old?.avant ?? avant, fr: fr.trim() }].slice(-40); saveSeries(); };
const lkAide = async q => { const c = { serie: q.serie }, m = q.model; if (!lkIA(m)) throw { kind: 'autre', msg: 'Ce traducteur ne sait pas faire ce travail.' }; if (!isLocal(m)) { if (!keys[models[m]?.provider]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[models[m]?.provider] || m}.` }; if (liveCap !== conf.cap) { liveCap = conf.cap; live0 = spent; } if (spent >= live0 + conf.cap) throw { kind: 'plafond', msg: `Plafond de ${usd(conf.cap)} atteint.` }; }
  try { const r = await lkApi('api/aide', 'POST', JSON.stringify({ ...sheet(c), terms: termsOf(c), ...q })); spent += r.cost || 0; return r; } catch (e) { spent += e?.cost || 0; throw e; } };
const lkClosed = () => { document.body.classList.remove('lecteur'); native({ cmd: 'ferme' }); };
const lkWait = async () => { for (let i = 0; busy && i < 1200; i++) await new Promise(r => setTimeout(r, 100)); if (busy) throw { kind: 'occupe', msg: 'Le moteur est déjà occupé.' }; };
$('#dlg').addEventListener('close', () => { if (document.body.classList.contains('lecteur')) lkClosed(); });
// --- Dialogues de la page : une seule page ouverte à la fois
// Convertisseur : l'app range elle-même les fichiers finis
const lkExport = exportDone; exportDone = (...a) => document.body.classList.contains('convertir') ? native({ cmd: 'converti' }) : lkExport(...a);
let LP = null, lkN = 0; const LR = new Map();
// Taille d'un groupe de pages : une demande a un coût fixe (consignes, contexte), autant le partager
const lkLot = m => { return m === 'apple' ? { pages: 3, bulles: 40 } : surPuce(m) ? { pages: 1, bulles: 24 } : !m ? { pages: 1, bulles: 99 } : ['pc', 'local'].includes(models[m]?.provider) ? { pages: 6, bulles: 18 } : models[m]?.provider === 'gemini' ? { pages: 12, bulles: 90, pause: 5 } : { pages: MAXP[m] || 6, bulles: 45 }; };
const lkChap = o => { const k = o.serie + '\u0001' + o.chap; let c = LK.get(k); if (!c) { LK.set(k, c = { serie: o.serie, chap: o.chap, mode: o.mode, notes: '', pages: [] }); if (LK.size > 4) LK.delete(LK.keys().next().value); } c.mode = o.mode; return c; };
const lkPut = (c, p) => { c.pages = [...c.pages.filter(q => q.i !== p.i), p].sort((a, b) => a.i - b.i); };
const lkBlob = async o => o.blob ?? (await fetch('data:' + o.type + ';base64,' + o.b64)).blob();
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
const lkMesure = (p, r) => { p.temps ??= {}; for (const k in r.temps) p.temps[k] = (p.temps[k] || 0) + r.temps[k]; return r; };
// Nombre de passages du détecteur pour une bande de cette hauteur
const lkPasses = (w, h) => { const l = Math.max(w, h), s = Math.min(w, h), t = s * 1.45; return l <= s * 1.9 ? 1 : 1 + Math.ceil((l - t) / (t * .82) - 1e-6); };
const lkFenetres = (W, H) => { const V = Math.floor(Math.min(W * 3, 8e6 / W)), ov = Math.floor(Math.min(W * .7, V * .4)), t = []; if (H <= V * 1.15) t.push([0, H]); else for (let y = 0; ; y += V - ov) { const a = Math.min(y, H - V); t.push([a, a + V]); if (a + V >= H) break; } return t; };
const lkFin = (W, H) => { const [a, z] = lkFenetres(W, H).at(-1); return z - a; };
async function lkRead(p, cur, o) { let joint = null, later = []; try {
  const W = cur.width, H = p.h = cur.height, see = async (bm, y, haut) => lkMesure(p, await vision.call({ bitmap: bm, serie: o.serie || 'x', haut }, [bm])).map(r => lkShift(r, y)), seam = []; p.w = W; p.bords = [false, false]; p.greffes = []; const C = p.ch; C.seams ??= new Map();
  for (const [d, q] of [[-1, o.avant], [1, o.apres]]) { if (!q) continue; const im = await createImageBitmap(await lkBlob(q)); try { if (im.width !== W) continue; const k = d < 0 ? 0 : 1, j = q.bulles && JSON.parse(q.bulles);
      // l'image voisine est déjà traduite : même bulle, même texte
      if (j?.bords?.[1 - k] && j.h === im.height) p.greffes.push(...(await lkUnpack(j.bubbles.filter(b => b.bord === -d))).map(b => ({ ...lkShift(b, d < 0 ? -im.height : H), bord: d })));
      // sinon la coupure est lue une seule fois, et sert aux deux images
      else { const up = d < 0 ? o.i - 1 : o.i, s = d < 0 ? 0 : H; let l = C.seams.get(up); if (!l) { let ok; C.seams.set(up, new Promise(r => ok = r)); l = [];
          // la suite tient dans le même passage que l'image : une seule recherche pour les deux
          if (d > 0) { const e = lkFin(W, H), b = [.7, .6, .5].map(x => Math.min(im.height, W * x | 0)).find(b => lkPasses(W, e + b) <= lkPasses(W, e)); if (b && (!lkFlat(cur, H - 6, 6) || !lkFlat(im, 0, 6))) { joint = { im: await createImageBitmap(im, 0, 0, W, b), b, up, ok }; p.bords[k] = true; continue; } } try { const [A, B] = d < 0 ? [im, cur] : [cur, im], a = Math.min(A.height, W * .7 | 0), b = Math.min(B.height, W * .7 | 0);
          if (!lkFlat(A, A.height - 6, 6) || !lkFlat(B, 0, 6)) for (const r of await see(lkPiece(W, [[A, A.height - a, a], [B, 0, b]]), -a)) if (r.py < -3 && r.py + r.patch.height > 3) l.push({ ...r, sid: up + ':' + l.length }); } finally { ok(l); } } later.push([l, s, d]); }
      p.bords[k] = true; } finally { im.close(); } }
  // image très haute : lue par fenêtres qui se recouvrent, chaque bulle étant prise là où elle est entière
  const t = lkFenetres(W, H);
  const got = []; for (let i = 0; i < t.length; i++) { const J = i === t.length - 1 ? joint : null; let [a, z] = t[i]; if (!J && lkFlat(cur, a, z - a)) continue; const lo = i ? (t[i - 1][1] + a) / 2 - W * .04 : -1e9, hi = i < t.length - 1 ? (z + t[i + 1][0]) / 2 + W * .04 : 1e9;
    const u = Math.max(40, W / 8 | 0), m = W * 1.45 + u; while (z - a > m && lkFlat(cur, a, 2 * u)) a += u; while (!J && z - a > m && lkFlat(cur, z - 2 * u, 2 * u)) z -= u; // le vide autour des cases ne coûte rien
    const found = await see(lkPiece(W, J ? [[cur, a, z - a], [J.im, 0, J.b]] : [[cur, a, z - a]]), a, J ? z - a : 0), across = J ? found.filter(r => r.py < H - 3 && r.py + r.patch.height > H + 3) : [];
    if (J) { const l = across.map((r, n) => ({ ...lkShift(r, -H), sid: J.up + ':' + n })); J.ok(l); J.fini = true; for (const r of l) seam.push({ ...lkShift(r, H), bord: 1 }); }
    for (const r of found) { if (across.includes(r)) continue; const c = r.py + r.patch.height / 2; if (c >= lo && c < hi && !got.some(x => lkOver(x, r) > .45)) got.push(r); } }
  for (const [l, s, d] of later) for (const r of await l) seam.push({ ...lkShift(r, s), bord: d });
  const old = await Promise.all(p.greffes.map(async b => { const m = await createImageBitmap(b.patch), r = { px: b.px, py: b.py, patch: { width: m.width, height: m.height } }; m.close(); return r; }));
  return [...got.filter(r => ![...seam, ...old].some(x => lkOver(x, r) > .2)), ...seam];
} finally { cur.close(); if (joint) { joint.im.close(); if (!joint.fini) joint.ok([]); } } }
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
      case 'fr': lkNote(p.ch.serie, b.en, b.fr, o.v); b.fr = o.v; b.ed = true; learn(o.v); break;
      case 'en': b.en = o.v; break;
      case 'moins': b.k = Math.max(.4, b.k * .9); break;
      case 'plus': b.k = Math.min(3, b.k * 1.1); break;
      case 'police': b.fsel = o.v; break;
      case 'italique': b.ital = b.ital ? 0 : 1; break;
      case 'original': p.bubbles.splice(o.k, 1); break;
      case 'vu': b.vu = true; break;
      case 'retraduire': { const t = await online(() => { fresh = true; return translate(p, p.bubbles.map(x => x.en), [o.k]); }); b.fr = t.fr[o.k]; b.ed = false; b.vu = false; msg = why(); break; }
      case 'versions': return { versions: await online(() => variants(p, b)) };
      case 'ajouter': { const v = o.v, m = Math.max(v.w, v.h) * .6 + 60, y0 = Math.max(0, Math.floor(v.y - m)), y1 = Math.min(p.h, Math.ceil(v.y + v.h + m)); // seule la bande utile est lue : une image de webtoon peut être immense
        const l = await online(async () => { const bm = await createImageBitmap(p.blob, 0, y0, p.w, y1 - y0), res = (await vision.call({ bitmap: bm, region: { ...v, y: v.y - y0 } }, [bm])).map(r => lkShift(r, y0)); return res.length ? addManual(p, res) : []; }); if (!l.length) throw { kind: 'vide', msg: 'Aucun texte lisible à cet endroit.' }; if (!p.bubbles.length && conf.model && !claudeOff) p.engine = conf.model; p.bubbles = order([...p.bubbles, ...l], p, p.w * 1.45); msg = why(); break; }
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
  async etat() { await this.pret(); await reModels(); const l = [{ id: '', nom: 'Hors ligne, gratuit', service: '', cle: true }, ...Object.keys(LABEL).filter(m => models[m] && models[m].provider !== 'local').map(m => ({ id: m, nom: LABEL[m], service: NAME[models[m].provider], payant: !isLocal(m), cle: !!keys[models[m].provider] }))]; return { traducteurs: l, choisi: lkVrai ?? conf.model }; },
  async choisir(m) { await this.pret(); await reModels(); if (m && !keys[models[m]?.provider]) return false; if (lkVrai !== null) { lkVrai = m; lkGarde = true; return true; } conf.model = $('#eng').value = m; await saveConf(); return true; },
  async signature(o) { await this.pret(); const v = vite; try { vite = !!o.vite; const l = [lkSign(o.serie, lkMod(o), o.mode)]; vite = false; const s = lkSign(o.serie, lkMod(o), o.mode); return s === l[0] ? l : [...l, s]; } finally { vite = v; } },
  async signatures(o) { const l = []; for (const m of o.modeles) l.push(await this.signature({ ...o, modele: m })); return l; },
  // Travail à la chaîne : lire (image), traduireLot (texte, plusieurs pages à la fois), rendre (image finie). Les trois avancent en même temps, sur des pages différentes.
  async lire(o) { return lkTry(async () => { await this.pret(); await fontsOK; vite = !!o.vite; const M = lkMod(o); if (M && !models[M]) throw { kind: 'local', msg: 'Ce traducteur n\'est plus disponible.' }; if (M && !keys[models[M].provider]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[models[M].provider]}.` };
    const t0 = performance.now(), c = lkChap(o), p = { blob: await lkBlob(o), st: '', bubbles: [], ch: c, i: o.i }, sig = lkSign(o.serie, lkMod(o), o.mode); await engines();
    for (const k of c.seams?.keys() ?? []) if (Math.abs(k - o.i) > 12 || (o.refaire && (k === o.i || k === o.i - 1))) c.seams.delete(k);
    const b = await createImageBitmap(p.blob), H0 = Math.min(b.height, b.width * 1.45); p.w = b.width; p.h = b.height;
    p.raw = await build(order(o.mode === 'w' ? await lkRead(p, b, o) : lkMesure(p, await vision.call({ bitmap: b, serie: o.serie || 'x' }, [b])), p, H0), []);
    const n = p.raw.length + (p.greffes?.length || 0); if (!n) return { sig, n: 0, ms: performance.now() - t0, temps: p.temps };
    const k = ++lkN; LR.set(k, { p, o, sig }); while (LR.size > 60) LR.delete(LR.keys().next().value); return { sig, n, cle: k, lot: lkLot(lkMod(o)), ms: performance.now() - t0, temps: p.temps }; }); },
  async traduireLot(o) { return lkTry(async () => { const l = o.cles.map(k => LR.get(k)); if (l.some(x => !x)) throw { kind: 'perdu', msg: 'Pages à relire.' }; await lkWait(); busy = true; lkVrai = conf.model; window.bulleArret = new AbortController(); const t0 = performance.now(); vite = !!o.vite; lkRegles = !!o.regles; lkPlus = null;
    try { claudeOff = relay = null; if (liveCap !== conf.cap) { liveCap = conf.cap; live0 = spent; } budget = live0 + conf.cap; conf.model = o.modele ?? lkVrai; strict = !!conf.model; fresh = !!o.refaire; await engines();
      l.sort((a, b) => a.o.i - b.o.i); const c = l[0].p.ch, sig = l[0].sig; if (o.memoire) lkPlus = { histoire: lkHist(c.serie, c.chap)?.tout || '', exemples: lkCorr(c.serie).slice(-12) }; if (c.sfrSig !== sig) { c.sfr = new Map(); c.sfrSig = sig; } for (const x of l) { x.p.warn = ''; lkPut(c, x.p); }
      const go = async g => { const U = [], seen = new Set(); for (const [k, x] of g.entries()) for (const b of x.p.raw) { if (b.sid) { if (seen.has(b.sid) || (!fresh && c.sfr.has(b.sid))) continue; seen.add(b.sid); } U.push([b, k + 1]); }
        if (U.length) { const t = await translate(g[0].p, U.map(u => u[0].en), undefined, g.length > 1 ? U.map(u => u[1]) : undefined); U.forEach(([b], i) => { b.fr = t.fr[i]; if (b.sid) c.sfr.set(b.sid, b.fr); }); for (const x of g) x.p.warn ||= g[0].p.warn; }
        for (const x of g) { const p = x.p; for (const b of p.raw) if (b.sid) b.fr = c.sfr.get(b.sid); p.bubbles = p.raw; delete p.raw; dropUnits(p); if (p.greffes?.length) p.bubbles = order([...p.bubbles, ...p.greffes], p, p.w * 1.45); delete p.greffes; p.engine = p.warn ? '' : conf.model; if (x.o.i === x.o.total) keepStory(c); } };
      try { await go(l); } catch (e) { if (!e?.split) throw e; for (const x of l) await go([x]); }
      return { ok: true, ms: performance.now() - t0, pages: l.length };
    } catch (e) { for (const x of l) if (x.p.raw) x.p.ch.pages = x.p.ch.pages.filter(q => q !== x.p); if (window.bulleArret?.signal.aborted) throw { kind: 'interrompu', msg: 'Une page affichée passe devant.' }; if (e?.halt) throw { kind: claudeOff?.kind || 'autre', msg: claudeOff?.msg || e.message }; throw e; }
    finally { lkPlus = null; window.bulleArret = null; busy = strict = fresh = false; budget = Infinity; conf.model = $('#eng').value = lkVrai; lkVrai = null; if (lkGarde) { lkGarde = false; await saveConf(); } } }); },
  async rendre(o) { return lkTry(async () => { const x = LR.get(o.cle); if (!x || x.p.raw) throw { kind: 'perdu', msg: 'Page à relire.' }; const { p, sig } = x, t0 = performance.now(); LR.delete(o.cle);
    const img = await lkImage(p), bulles = await lkPack(p); if (p !== LP) { p.blob = null; for (const q of p.bubbles) q.patch = null; } return { sig, n: p.bubbles.length, sure: !p.warn, fr: o.texte ? p.bubbles.map(q => [q.en, q.fr]) : undefined, ...img, bulles, ms: performance.now() - t0 }; }); },
  // Chapitre fini : relecture (o.relire) puis résumé (o.resumer). o.pages : [{ i, bulles }], dans l'ordre.
  async finir(o) { return lkTry(async () => { await this.pret(); await loadWords().catch(() => {}); const t0 = performance.now(), m = o.modele ?? conf.model, L = [], corrections = [], had = new Map();
    for (const p of o.pages) JSON.parse(p.bulles).bubbles.forEach((b, k) => { if (!b.en?.trim() || !b.fr?.trim()) return; const x = { i: p.i, k, en: b.en, fr: b.fr, ed: !!b.ed }; const j = b.bord ? had.get(b.en + '\u0001' + b.fr) : null; if (j) return j.jumelles.push(x); x.jumelles = []; if (b.bord) had.set(b.en + '\u0001' + b.fr, x); L.push(x); });
    if (!L.length) return { corrections, vide: true }; const avant = lkHist(o.serie, o.chap), q = { serie: o.serie, chapitre: o.chap, model: m, resume: avant?.tout || '' };
    if (o.relire) for (let a = 0; a < L.length; a += 50) { const g = L.slice(a, a + 50), r = await lkAide({ ...q, kind: 'relire', exemples: lkCorr(o.serie).slice(-12), lignes: g.map((x, id) => ({ id, en: x.en, fr: x.fr })) });
      // un relecteur qui veut tout refaire s'est trompé de travail : on garde la traduction
      const l = (r.corrections || []).filter((c, n, all) => { const x = g[c.id], f = c.fr?.trim(); return x && !x.ed && f && norm(f) !== norm(x.fr) && all.findIndex(d => d.id === c.id) === n && f.length <= Math.max(12, x.en.length * 1.6, c.pourquoi === 'longueur' ? 0 : x.fr.length * 1.25) && (c.pourquoi !== 'longueur' || f.length < x.fr.length); });
      if (l.length > Math.max(3, g.length * .4)) continue; for (const c of l) { const x = g[c.id], f = post(c.fr.replace(/\s+/g, ' ').trim()); for (const y of [x, ...x.jumelles]) corrections.push({ i: y.i, k: y.k, en: y.en, avant: y.fr, fr: f, pourquoi: c.pourquoi || '' }); x.fr = f; } }
    let resume = '', chapitre = ''; if (o.resumer) { let tout = avant?.tout || ''; for (let a = 0; a < L.length; a += 160) { const r = await lkAide({ ...q, kind: 'resumer', resume: tout, exemples: [], lignes: L.slice(a, a + 160).map((x, id) => ({ id, en: '', fr: x.fr })) }); tout = r.resume.trim().slice(0, 1600); chapitre = [chapitre, (r.chapitre || '').trim()].filter(Boolean).join(' ').slice(0, 900); }
      const S = sget(o.serie), h = S.histoire ??= {}; h[o.chap] = { tout, chapitre }; const k = Object.keys(h).sort(coll.compare); while (k.length > 60) delete h[k.shift()]; saveSeries(); resume = tout; }
    return { corrections, resume, chapitre, ms: performance.now() - t0 }; }); },
  // Change des répliques dans une page déjà traduite, sans rien redemander. o.textes : { numéro: français }
  async appliquer(o) { return lkTry(async () => { await this.pret(); await fontsOK; const q = JSON.parse(o.bulles), c = lkChap(o), p = { blob: await lkBlob(o), ch: c, i: o.i, engine: q.engine, bords: q.bords }, b = await createImageBitmap(p.blob); p.w = b.width; p.h = b.height; b.close();
    p.bubbles = await lkUnpack(q.bubbles); for (const k in o.textes) { const b = p.bubbles[k]; if (b) { b.fr = o.textes[k]; if (p.engine) remember(memKey(p.engine, c)(b.en), b.fr); } } return { ...await lkImage(p), bulles: await lkPack(p) }; }); },
  // Chapitre confié au PC : tout ce que l'appareil sait de la série part avec lui, et l'histoire écrite là-bas revient
  async contexte(o) { await this.pret(); const s = series[skey(o.serie)] || {}, h = lkHist(o.serie, o.chap); return { serie: { ...s, histoire: h ? { [h.chap]: { tout: h.tout, chapitre: h.chapitre } } : {} }, style: conf.style }; },
  async retenir(o) { await this.pret(); const S = sget(o.serie), h = S.histoire ??= {}; h[o.chap] = { tout: o.tout, chapitre: o.chapitre }; const k = Object.keys(h).sort(coll.compare); while (k.length > 60) delete h[k.shift()]; saveSeries(); return true; },
  async histoire(o) { return lkTry(async () => { await this.pret(); return lkHist(o.serie, o.chap, true) || {}; }); },
  // Résumé de la série et titres de chapitres
  async textes(o) { return lkTry(async () => { await this.pret(); await reModels(); const m = o.modele ?? conf.model; if (lkIA(m)) return { l: (await lkAide({ serie: o.serie || '', model: m, kind: 'textes', textes: o.l })).textes };
    if (m) { const r = await lkApi('api/translate', 'POST', JSON.stringify({ model: m, serie: '', bubbles: o.l.map((en, id) => ({ id, en })), only: [], terms: [] })); spent += r.cost || 0; return { l: o.l.map((_, i) => r.t.find(t => t.id === i)?.fr || '') }; }
    await engines(); await mt.ready(); const l = []; for (const t of o.l) { const s = t.split(/(?<=[.!?…])\s+/); l.push((await mt.call({ texts: s })).join(' ')); } return { l }; }); },
  // Laisse la place à une page affichée : la demande en cours est abandonnée, ses pages restent lues.
  interrompre() { window.bulleArret?.abort(); return true; },
  oublier(l) { for (const k of l) LR.delete(k); return true; },
  // Une page d'un seul coup. Ne lève jamais d'exception : les erreurs reviennent en clair.
  async traduire(o) { const a = await this.lire(o); if (a.err || !a.n) return a; const b = await this.traduireLot({ cles: [a.cle], modele: o.modele, refaire: o.refaire, vite: o.vite }); if (b.err) { LR.delete(a.cle); return b; } return this.rendre({ cle: a.cle, texte: o.texte }); },
  // Données des écrans de réglages, dessinés par l'app
  async reglage(o) { return lkTry(async () => { await this.pret(); const S = o.serie ? sget(o.serie) : null, prix = m => { const x = 20 * guessCost(m); return (x < .1 ? x.toFixed(2) : x.toFixed(1) + '0').replace('.', ',') + ' $'; };
    const pc = async r => { await reModels(); return { relie: !!r.linked, pret: !!r.up, ollama: !!r.ollama, nom: r.name || '', modeles: Object.keys(LABEL).filter(m => models[m]?.provider === 'pc').map(m => LABEL[m]) }; };
    switch (o.q) {
      case 'cles': return { style: conf.style ?? 'libre', plafond: conf.cap, memoire: mem.size, services: Object.keys(WHERE).map(p => ({ id: p, nom: NAME[p], cle: !!keys[p], site: WHERE[p][0], info: WHERE[p][1].replace(/ Yomibulle groupe .*$/, ''), modeles: Object.keys(LABEL).filter(m => models[m]?.provider === p).map(m => ({ nom: LABEL[m], prix: prix(m) })) })) };
      case 'style': conf.style = o.v; await saveConf(); return {};
      case 'plafond': if (!(o.v > 0)) throw { msg: 'Indique un plafond supérieur à 0.' }; conf.cap = o.v; await saveConf(); return {};
      case 'cle': await api('api/key?p=' + o.service, 'PUT', o.v.trim()); keys[o.service] = true; return {};
      case 'cle-retiree': await fetch('api/key?p=' + o.service, { method: 'DELETE', headers: H }); keys[o.service] = false; if (prov() === o.service) { conf.model = $('#eng').value = ''; await saveConf(); } return {};
      case 'quota': { const r = await api('api/deepl', 'GET'); return { utilises: r.character_count, limite: r.character_limit }; }
      case 'memoire': mem.clear(); memNew = []; await fetch('api/mem', { method: 'DELETE', headers: H }); return {};
      case 'serie': return { termes: S.terms, persos: S.chars || [], relations: S.rel || [], corrigees: (S.corr || []).length };
      case 'termes': S.terms = o.v; saveSeries(); return {};
      case 'persos': S.chars = o.v; S.rel = o.relations; saveSeries(); return {};
      case 'noms': { const n = chapters.length; for (const x of LK.values()) if (skey(x.serie) === skey(o.serie)) chapters.push(x); try { return { noms: (await suggest({ serie: o.serie }, o.sauf.map(x => x.toLowerCase()))).map(x => x[0]) }; } finally { chapters.length = n; } }
      case 'pc': return pc(await api('api/pc', 'GET'));
      case 'pc-relier': { const r = await pc(await api('api/pc?name=' + encodeURIComponent(DEVICE), 'PUT', o.v.trim())), m = Object.keys(LABEL).find(m => models[m]?.provider === 'pc'); if (m && models[conf.model]?.provider !== 'pc') { conf.model = $('#eng').value = m; await saveConf(); } return { ...r, choisi: LABEL[m] || '' }; }
      case 'pc-delier': await api('api/pc', 'DELETE'); await reModels(); await saveConf(); return pc({});
    } }); },
  async ouvrir() { await this.pret(); document.body.classList.add('convertir'); view('conv'); return true; },
  fermer() { if (document.body.classList.contains('convertir')) { stop = true; document.body.classList.remove('convertir'); $('#conv').hidden = true; } const d = $('#dlg'); if (d.open) d.close(); return true; } };
