

// --- Aidoku FR : pont entre le lecteur (Swift) et le moteur. Ajouté à la fin de app.mjs, il voit donc tout ce qui précède.
const LK = new Map(); let serieOK;
const seriesReady = () => serieOK ??= api('api/series', 'GET').then(r => { if (!Object.keys(series).length) series = r; }).catch(() => {});
const lkSign = (serie, local) => { const c = { serie }, m = local ? '' : conf.model; return hash(JSON.stringify([m, m ? conf.style ?? 'libre' : '', termsOf(c), m ? sheet(c) : 0, series[skey(serie)]?.font || ''])); };
const lkClosed = () => { document.body.classList.remove('lecteur'); native({ cmd: 'ferme' }); };
const lkWait = async () => { for (let i = 0; busy && i < 1200; i++) await new Promise(r => setTimeout(r, 100)); if (busy) throw { kind: 'occupe', msg: 'Le moteur est déjà occupé.' }; };
$('#dlg').addEventListener('close', () => { if (document.body.classList.contains('lecteur')) lkClosed(); });
window.lecteur = {
  async pret() { await confOK; await seriesReady(); await memOK; return true; },
  // État des réglages, pour l'écran de l'app
  async etat() { await this.pret(); const l = [{ id: '', nom: 'Hors ligne, gratuit', service: '', cle: true }, ...Object.keys(LABEL).filter(m => models[m] && models[m].provider !== 'local').map(m => ({ id: m, nom: LABEL[m], service: NAME[models[m].provider], cle: !!keys[models[m].provider] }))]; return { traducteurs: l, choisi: conf.model }; },
  async choisir(m) { await this.pret(); if (m && !keys[models[m]?.provider]) return false; conf.model = $('#eng').value = m; await saveConf(); return true; },
  async signature(o) { await this.pret(); return lkSign(o.serie, o.local); },
  // Traduit une page et renvoie l'image finie. Ne lève jamais d'exception : les erreurs reviennent en clair.
  async traduire(o) { let c, p, had;
    try { await this.pret(); await lkWait(); await fontsOK;
      if (!o.local && conf.model && !keys[prov()]) throw { kind: 'cle', msg: `Il manque une clé pour ${NAME[prov()]}.` };
      const k = o.serie + '\u0001' + o.chap; c = LK.get(k); if (!c) { LK.set(k, c = { serie: o.serie, chap: o.chap, mode: o.mode, notes: '', pages: [] }); if (LK.size > 4) LK.delete(LK.keys().next().value); } c.mode = o.mode;
      had = c.pages; p = { blob: await (await fetch('data:' + o.type + ';base64,' + o.b64)).blob(), st: '', bubbles: [], ch: c, i: o.i };
      c.pages = [...had.filter(q => q.i !== o.i), p].sort((a, b) => a.i - b.i);
      const sig = lkSign(o.serie, o.local), m = conf.model; if (o.local) conf.model = ''; fresh = !!o.refaire;
      try { await translateLive(p, true); } finally { fresh = false; if (o.local) conf.model = m; }
      if (!p.bubbles.length) { c.pages = c.pages.filter(q => q !== p); return { sig, n: 0 }; }
      const cv = document.createElement('canvas'); await render(p, cv, true); const b = await new Promise(r => cv.toBlob(r, 'image/jpeg', .92)); cv.width = cv.height = 0; if (!b) throw Error('image trop grande');
      p.blob = null; for (const q of p.bubbles) q.patch = null; if (o.i === o.total) keepStory(c); const sure = !p.warn;
      return { sig, n: p.bubbles.length, sure, fr: o.texte ? p.bubbles.map(x => [x.en, x.fr]) : undefined, b64: (await b64(b)).split(',')[1] };
    } catch (e) { if (c && had) c.pages = had; return { err: e?.msg || e?.message || String(e), kind: e?.kind || claudeOff?.kind || 'autre' }; } },
  // Ouvre une fenêtre de réglages de BulleFR en plein écran
  async ouvrir(q, serie, code) { await this.pret(); await lkWait(); const d = $('#dlg'); if (d.open) { document.body.classList.remove('lecteur'); d.close(); await new Promise(r => setTimeout(r, 60)); } document.body.classList.add('lecteur'); const c = { serie, chap: '', pages: [] };
    const open = chapters.length; if (serie) for (const x of LK.values()) if (x.serie === serie) chapters.push(x); d.addEventListener('close', () => { chapters.length = open; }, { once: true });
    if (q === 'cles') keyDlg(); if (q === 'lexique') lexDlg(c); if (q === 'persos') castDlg(c);
    for (const e of d.querySelectorAll('p.dim')) if (e.textContent.startsWith('Les pages déjà traduites')) e.textContent = 'Les pages déjà traduites de cette série seront refaites.';
    if (q === 'pc') { await pcDlg(code); const l = d.querySelectorAll('ol li'); if (l.length > 1) l[1].textContent = 'Ferme cette fenêtre, puis touche « Scanner le code du PC ».'; } return true; },
  fermer() { const d = $('#dlg'); if (d.open) d.close(); return true; } };
