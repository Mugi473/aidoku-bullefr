

// --- Aidoku FR : pont entre le lecteur (Swift) et le moteur. Ajouté à la fin de app.mjs, il voit donc tout ce qui précède.
const LK = new Map(); let serieOK;
const seriesReady = () => serieOK ??= api('api/series', 'GET').then(r => { if (!Object.keys(series).length) series = r; }).catch(() => {});
const lkSign = (serie, local) => { const c = { serie }, m = local ? '' : conf.model; return hash(JSON.stringify(['forme2', m, m ? conf.style ?? 'libre' : '', termsOf(c), m ? sheet(c) : 0, series[skey(serie)]?.font || ''])); };
const lkClosed = () => { document.body.classList.remove('lecteur'); native({ cmd: 'ferme' }); };
const lkWait = async () => { for (let i = 0; busy && i < 1200; i++) await new Promise(r => setTimeout(r, 100)); if (busy) throw { kind: 'occupe', msg: 'Le moteur est déjà occupé.' }; };
$('#dlg').addEventListener('close', () => { if (document.body.classList.contains('lecteur')) lkClosed(); });
// --- Dialogues de la page : une seule page ouverte à la fois
let LP = null;
const lkChap = o => { const k = o.serie + '\u0001' + o.chap; let c = LK.get(k); if (!c) { LK.set(k, c = { serie: o.serie, chap: o.chap, mode: o.mode, notes: '', pages: [] }); if (LK.size > 4) LK.delete(LK.keys().next().value); } c.mode = o.mode; return c; };
const lkPut = (c, p) => { c.pages = [...c.pages.filter(q => q.i !== p.i), p].sort((a, b) => a.i - b.i); };
const lkBlob = async o => (await fetch('data:' + o.type + ';base64,' + o.b64)).blob();
const lkPack = async p => JSON.stringify({ engine: p.engine || '', bubbles: await Promise.all(p.bubbles.map(async b => ({ ...b, patch: await b64(b.patch) }))) });
const lkImage = async p => { const cv = document.createElement('canvas'); await render(p, cv, true); const b = await new Promise(r => cv.toBlob(r, 'image/jpeg', .92)); cv.width = cv.height = 0; if (!b) throw Error('image trop grande'); return (await b64(b)).split(',')[1]; };
const lkView = p => ({ service: p.engine ? LABEL[p.engine] || p.engine : 'le moteur hors ligne', enligne: !!conf.model, w: p.w, h: p.h, polices: Object.entries(FONTS).map(([id, f]) => [id, f.label]),
  bulles: p.bubbles.map(b => ({ en: b.en, fr: b.fr, police: b.fsel || '', reconnue: FONTS[fontOf({ ...b, fsel: '' }, p.ch)[0]].label, ital: !!b.ital, petit: !!b.tight, alerte: issues(b, p.ch).join(' '), boite: [b.x, b.y, b.w, b.h] })) });
const lkOut = async (p, msg) => { const img = await lkImage(p); return { b64: img, bulles: await lkPack(p), vue: lkView(p), msg: msg || '' }; };
const lkTry = async f => { try { return await f(); } catch (e) { return { err: e?.msg || e?.message || String(e), kind: e?.kind || 'autre' }; } };
window.lecteur = {
  async page(o) { return lkTry(async () => { await this.pret(); await fontsOK; await loadWords().catch(() => {}); const c = lkChap(o), q = o.bulles ? JSON.parse(o.bulles) : { engine: '', bubbles: [] };
    const p = { blob: await lkBlob(o), st: 'ok', ch: c, i: o.i, engine: q.engine, bubbles: await Promise.all(q.bubbles.map(async b => ({ ...b, patch: await (await fetch(b.patch)).blob() }))) }; const b = await createImageBitmap(p.blob); p.w = b.width; p.h = b.height; b.close(); lkPut(c, p); fit(p); LP = p; return { vue: lkView(p) }; }); },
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
  async fermerPage() { if (LP) { LP.blob = null; for (const b of LP.bubbles) b.patch = null; LP = null; } return true; },
  async pret() { await confOK; await seriesReady(); await memOK; return true; },
  // État des réglages, pour l'écran de l'app
  async etat() { await this.pret(); const l = [{ id: '', nom: 'Hors ligne, gratuit', service: '', cle: true }, ...Object.keys(LABEL).filter(m => models[m] && models[m].provider !== 'local').map(m => ({ id: m, nom: LABEL[m], service: NAME[models[m].provider], cle: !!keys[models[m].provider] }))]; return { traducteurs: l, choisi: conf.model }; },
  async choisir(m) { await this.pret(); if (m && !keys[models[m]?.provider]) return false; conf.model = $('#eng').value = m; await saveConf(); return true; },
  async signature(o) { await this.pret(); return lkSign(o.serie, o.local); },
  // Traduit une page et renvoie l'image finie. Ne lève jamais d'exception : les erreurs reviennent en clair.
  async traduire(o) { let c, p, had;
    try { await this.pret(); await lkWait(); await fontsOK;
      if (!o.local && conf.model && !keys[prov()]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[prov()]}.` };
      c = lkChap(o); had = c.pages; p = { blob: await lkBlob(o), st: '', bubbles: [], ch: c, i: o.i }; lkPut(c, p);
      const sig = lkSign(o.serie, o.local), m = conf.model; if (o.local) conf.model = ''; fresh = !!o.refaire;
      try { await translateLive(p, true); } finally { fresh = false; if (o.local) conf.model = m; }
      if (!p.bubbles.length) { c.pages = c.pages.filter(q => q !== p); return { sig, n: 0 }; }
      p.engine = o.local || !p.warn ? (o.local ? '' : conf.model) : ''; const img = await lkImage(p), bulles = await lkPack(p);
      if (p !== LP) { p.blob = null; for (const q of p.bubbles) q.patch = null; } if (o.i === o.total) keepStory(c);
      return { sig, n: p.bubbles.length, sure: !p.warn, fr: o.texte ? p.bubbles.map(x => [x.en, x.fr]) : undefined, b64: img, bulles };
    } catch (e) { if (c && had) c.pages = had; return { err: e?.msg || e?.message || String(e), kind: e?.kind || claudeOff?.kind || 'autre' }; } },
  // Ouvre une fenêtre de réglages de BulleFR en plein écran
  async ouvrir(q, serie, code) { await this.pret(); await lkWait(); const d = $('#dlg'); if (d.open) { document.body.classList.remove('lecteur'); d.close(); await new Promise(r => setTimeout(r, 60)); } document.body.classList.add('lecteur'); const c = { serie, chap: '', pages: [] };
    const open = chapters.length; if (serie) for (const x of LK.values()) if (x.serie === serie) chapters.push(x); d.addEventListener('close', () => { chapters.length = open; }, { once: true });
    if (q === 'cles') keyDlg(); if (q === 'lexique') lexDlg(c); if (q === 'persos') castDlg(c);
    for (const e of d.querySelectorAll('p.dim')) if (e.textContent.startsWith('Les pages déjà traduites')) e.textContent = 'Les pages déjà traduites de cette série seront refaites.';
    if (q === 'pc') { await pcDlg(code); const l = d.querySelectorAll('ol li'); if (l.length > 1) l[1].textContent = 'Ferme cette fenêtre, puis touche « Scanner le code du PC ».'; } return true; },
  fermer() { const d = $('#dlg'); if (d.open) d.close(); return true; } };
