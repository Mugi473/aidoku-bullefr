// --- Yomibulle PC : traduction pendant la lecture, pour l'application Windows.
// Ajoutée après relais.mjs. Le serveur choisit l'ordre (lecture.go) ; ici, on lit les images, on traduit et on dessine, les trois en même temps.
const lcApi = (p, m = 'GET', b) => lkApi('api/lecture/' + p, m, b === undefined ? undefined : JSON.stringify(b)), lcQ = (c, i) => `?c=${encodeURIComponent(c)}&i=${i}`;
const lcImage = async (c, i) => { const r = await rxFetch('api/lecture/image' + lcQ(c, i), { headers: H }); if (!r.ok) throw { kind: 'page', msg: 'Page absente.' }; return r.blob(); };
const lcPose = (c, i, p) => lcApi('page' + lcQ(c, i), 'PUT', p);
let lcLues = [], lcLit = 0, lcTextes = []; // pages lues qui attendent leur texte, lectures en cours, pages à dessiner
let lcNeuf = () => {}; const lcAttente = () => new Promise(r => lcNeuf = r); // une page de plus à traduire

async function lcSigne(q) { await window.lecteur.pret(); await reModels(); await lcApi('signatures' + lcQ(q.c, 0), 'PUT', await window.lecteur.signature({ serie: q.chap.serie, mode: q.chap.mode, vite: q.vite })); }

async function lcUne(q) { const { c, i, chap: h, total } = q, o = { serie: h.serie, chap: h.chap, mode: h.mode, i, total, vite: q.vite, refaire: q.refaire };
  try { o.blob = await lcImage(c, i);
    // en webtoon, une bulle peut être à cheval sur deux images
    if (h.mode === 'w') for (const [nom, k] of [['avant', i - 1], ['apres', i + 1]]) if (k >= 1 && k <= total) { const blob = await lcImage(c, k).catch(() => null); if (blob) o[nom] = { blob, bulles: (await lcApi('bulles' + lcQ(c, k))) || undefined }; }
    const r = await window.lecteur.lire(o); if (r.err) throw { kind: r.kind, msg: r.err };
    if (!r.n) return await lcPose(c, i, { st: 'vide', sig: r.sig });
    lcLues.push({ c, i, n: r.n, pages: r.lot.pages, bulles: r.lot.bulles, sig: r.sig, cle: r.cle, refaire: q.refaire, vite: q.vite }); lcNeuf();
  } catch (e) { const kind = e?.kind || 'page', msg = e?.msg || e?.message || String(e);
    if (['page', 'autre', 'moteur'].includes(kind)) return lcPose(c, i, { st: 'err', msg });
    await lcApi('panne', 'PUT', { kind, msg }); await rxDodo(2000); await lcApi('relire' + lcQ(c, i), 'POST'); } }

// Deux images sont lues à la fois : pendant que le GPU cherche les bulles de l'une, l'autre se prépare
async function lcLecteur() { let v = 0; for (;;) try {
    const n = lcLues.length + lcLit, q = await lcApi('prochaine?lues=' + n);
    if (!q && n) { await rxDodo(150); continue; }
    if (!q) { v = await lcApi('attendre?v=' + v); continue; }
    if (!q.i) { await lcSigne(q); continue; }
    lcLit++; try { await lcUne(q); } finally { lcLit--; }
  } catch (e) { console.error('lecture', e); await rxDodo(1000); } }

// Ce qui a été lu et ne sert plus : la page sera relue si on y revient
const lcOublie = l => { window.lecteur.oublier(l.map(x => x.cle)); lcLues = lcLues.filter(x => !l.includes(x)); };

async function lcTraducteur() { for (;;) try {
    if (!lcLues.length) { await lcAttente(); continue; }
    const d = await lcApi('choisir', 'POST', lcLues.map(({ c, i, n, pages, bulles, sig }) => ({ c, i, n, pages, bulles, sig }))), de = l => (l || []).map(r => lcLues.find(x => x.c === r.c && x.i === r.i)).filter(Boolean);
    lcOublie(de(d.perdues)); const g = de(d.groupe); if (!g.length) { await rxDodo(100); continue; }
    lcLues = lcLues.filter(x => !g.includes(x));
    const r = await window.lecteur.traduireLot({ cles: g.map(x => x.cle), vite: g[0].vite, refaire: g.some(x => x.refaire) });
    if (r.err) { if (r.kind === 'interrompu') { lcLues.push(...g); continue; }
      window.lecteur.oublier(g.map(x => x.cle)); for (const x of g) await lcApi('relire' + lcQ(x.c, x.i), 'POST');
      if (r.kind !== 'perdu' && r.kind !== 'occupe') await lcApi('panne', 'PUT', { kind: r.kind, msg: r.err }); continue; }
    // dessinées pendant que le texte des suivantes se fait déjà
    lcTextes.push(...g); lcDessine();
  } catch (e) { console.error('lecture', e); await rxDodo(1000); } }

// Une image à la fois, celle à l'écran d'abord
let lcOccupe = false;
async function lcDessine() { if (lcOccupe) return; lcOccupe = true;
  try { while (lcTextes.length) { const k = lcTextes.length > 1 ? await lcApi('pressee', 'POST', lcTextes.map(({ c, i }) => ({ c, i }))).catch(() => 0) : 0, [x] = lcTextes.splice(k, 1);
    const p = await window.lecteur.rendre({ cle: x.cle }).catch(e => ({ err: String(e) }));
    await lcPose(x.c, x.i, p.err ? { st: 'err', msg: p.err } : { st: 'ok', sig: p.sure ? p.sig : 'partiel', b64: p.b64, tranches: p.tranches, w: p.w, h: p.h, bulles: p.bulles }).catch(e => console.error('lecture', e)); } }
  finally { lcOccupe = false; } }

// Demandes de l'application : réglages, traducteurs, et place à une page plus pressée
const lcPermis = ['etat', 'choisir', 'reglage'];
// Les modèles installés sur ce PC viennent d'abord : gratuits et rapides. Le pont les ignore, car un iPad ne peut pas s'en servir
async function lcEtat() { const e = await window.lecteur.etat(), g = await lkApi('api/local', 'GET').catch(() => null), la = g?.models || [];
  const l = Object.keys(LOCAL).filter(m => models[m] && (la.includes(m) || m === e.choisi)).map(m => ({ id: m, nom: LOCAL[m][0], service: NAME.local, payant: false, cle: true })); return { ...e, traducteurs: [...l, ...e.traducteurs] }; }
async function lcEvenements() { for (;;) try { const e = await lcApi('evenement'); if (!e) continue;
    if (e.type === 'interrompre') { window.lecteur.interrompre(); continue; }
    (async () => { let r; try { r = e.f === 'etat' ? await lcEtat() : Object.hasOwn(atPlus, e.f) ? await atPlus[e.f](e.o ?? {}) : lcPermis.includes(e.f) ? await window.lecteur[e.f](e.o ?? undefined) : { err: 'demande inconnue' }; } catch (x) { r = { err: x?.msg || x?.message || String(x) }; } await lcApi('reponse' + lcQ('', e.id), 'PUT', r ?? null); })().catch(x => console.error('lecture', x));
  } catch (e) { console.error('lecture', e); await rxDodo(1000); } }

if (rxSeul) (async () => { await lcApi('bonjour', 'POST').catch(() => {}); lcEvenements(); lcLecteur(); lcLecteur(); lcTraducteur(); await window.lecteur.pret(); await engines(); })();
