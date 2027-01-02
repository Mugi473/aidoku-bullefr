// --- Yomibulle PC : page cachée qui traduit seule les chapitres envoyés par l'iPad et l'iPhone.
// Ajoutée après app.mjs et pont.mjs. Lexique, personnages, histoire et style viennent de l'appareil : rien n'est écrit dans les réglages du PC.
const rxSeul = new URLSearchParams(location.search).has('seul'); // seulement la lecture : les réglages sont alors ceux de ce PC
const rxVrai = window.fetch.bind(window);
// chapitres reçus : le serveur sait que ces traductions peuvent laisser passer la lecture
const rxFetch = rxSeul ? rxVrai : (u, o) => rxVrai(u, { ...o, headers: { ...o?.headers, 'X-Envois': '1' } });
window.fetch = (u, o) => !rxSeul && o?.method && o.method !== 'GET' && /^\/?api\/(series|conf|mem)\b/.test(String(u)) ? Promise.resolve(new Response('true', { headers: { 'Content-Type': 'application/json' } })) : rxFetch(u, o);
const rxDodo = ms => new Promise(r => setTimeout(r, ms)), rxQ = (j, i) => `d=${j.dev}&j=${j.id}` + (i ? `&i=${i}` : '');
const rxSuivi = (j, s) => lkApi('api/envois/suivi?' + rxQ(j), 'PUT', JSON.stringify(s));
const rxPose = (j, i, p) => lkApi('api/envois/page?' + rxQ(j, i), 'PUT', JSON.stringify(p));
const rxImage = async (j, i) => { const r = await rxFetch('api/envois/page?' + rxQ(j, i), { headers: H }); if (!r.ok) throw { kind: 'page', msg: 'Page absente.' }; return r.blob(); };
const rxBulles = (j, i) => lkApi('api/envois/bulles?' + rxQ(j, i), 'GET');
const rxHistoires = new Map(); // histoire écrite ici, pas encore connue de l'appareil
// la page a été traduite par « Gemma sur ce PC » : vu de l'appareil, c'est « mon PC »
const rxNom = bulles => { const q = JSON.parse(bulles); if (q.engine && !q.engine.startsWith('pc:')) q.engine = 'pc:' + q.engine; return JSON.stringify(q); };
const rxRecues = j => Object.entries(j.pages).filter(([, p]) => p.st === 'recue').map(([i]) => +i).sort((a, b) => a - b);
// en webtoon, une bulle peut être à cheval sur deux images : les voisines doivent être là
const rxPrete = (j, i) => j.mode !== 'w' || [i - 1, i + 1].every(k => k < 1 || k > j.total || j.pages[k]);
const rxPretes = j => rxRecues(j).filter(i => rxPrete(j, i));
const rxComplet = j => Object.keys(j.pages).length === j.total && !rxRecues(j).length;

async function rxPrepare(j) { await window.lecteur.pret(); await reModels(); const c = j.contexte || {}, k = skey(j.serie), h = rxHistoires.get(k) || {};
  series[k] = { terms: [], ...c.serie, histoire: { ...h, ...c.serie?.histoire } }; conf.style = c.style ?? undefined; conf.vite = !!j.vite; conf.relais = ''; }

async function rxLire(j, i) { const o = { serie: j.serie, chap: j.chap, i, total: j.total, mode: j.mode, vite: j.vite, modele: j.model, blob: await rxImage(j, i) };
  if (j.mode === 'w') for (const [nom, k] of [['avant', i - 1], ['apres', i + 1]]) if (k >= 1 && k <= j.total) { o[nom] = { blob: await rxImage(j, k) }; if (j.pages[k]?.st === 'ok') o[nom].bulles = await rxBulles(j, k).catch(() => undefined); }
  return { i, ...await window.lecteur.lire(o) }; }

// Un paquet de pages : lues deux à la fois, traduites ensemble, dessinées une par une
async function rxPaquet(j, lues) { const pose = async (i, p) => { j.pages[i] = { ...j.pages[i], st: p.st }; await rxPose(j, i, p); };
  for (const l of lues) if (l.err) await pose(l.i, { st: 'err', msg: l.err }); else if (!l.n) await pose(l.i, { st: 'vide' });
  let l = lues.filter(x => x.cle); while (l.length) { const g = [l.shift()]; let n = g[0].n; while (l.length && g.length < g[0].lot.pages && n + l[0].n <= g[0].lot.bulles) { n += l[0].n; g.push(l.shift()); }
    let r; for (let essai = 0; ; essai++) { await lkApi('api/envois/tour', 'GET'); r = await window.lecteur.traduireLot({ cles: g.map(x => x.cle), modele: j.model, vite: j.vite, memoire: j.memoire }); if (r.kind === 'interrompu') { essai--; continue; } if (!r.err || essai >= 2) break; if (['perdu', 'refus'].includes(r.kind)) break; await rxSuivi(j, { etape: r.err }); await rxDodo(8000 * (essai + 1)); }
    if (r.err) { window.lecteur.oublier(g.map(x => x.cle)); if (r.kind === 'local' || r.kind === 'reseau') throw { attendre: true, msg: r.err }; for (const x of g) await pose(x.i, { st: 'err', msg: r.err }); continue; }
    await rxSuivi(j, { etape: '' });
    for (const x of g) { const p = await window.lecteur.rendre({ cle: x.cle }); if (p.err) await pose(x.i, { st: 'err', msg: p.err }); else await pose(x.i, { st: 'ok', b64: p.b64, tranches: p.tranches, w: p.w, h: p.h, bulles: rxNom(p.bulles) }); } } }

// Chapitre fini : relecture, résumé, puis corrections posées dans les pages
async function rxFinir(j) { const ok = Object.entries(j.pages).filter(([, p]) => p.st === 'ok').map(([i]) => +i).sort((a, b) => a - b); let histoire, erreur = '';
  if (ok.length && (j.relire || j.resumer) && !/translategemma/.test(j.model)) { await rxSuivi(j, { etape: j.relire ? 'Relecture' : 'Résumé' }); const pages = []; for (const i of ok) pages.push({ i, bulles: await rxBulles(j, i) });
    let r; do { await lkApi('api/envois/tour', 'GET'); r = await window.lecteur.finir({ serie: j.serie, chap: j.chap, modele: j.model, relire: j.relire, resumer: j.resumer, pages }); } while (r.kind === 'interrompu');
    if (r.err) erreur = r.err; else { if (r.resume) { histoire = { tout: r.resume, chapitre: r.chapitre }; const k = skey(j.serie); rxHistoires.set(k, { ...rxHistoires.get(k), [j.chap]: histoire }); }
      const par = new Map(); for (const c of r.corrections) par.set(c.i, { ...par.get(c.i), [c.k]: c.fr });
      for (const [i, textes] of par) { const p = await window.lecteur.appliquer({ serie: j.serie, chap: j.chap, mode: j.mode, i, total: j.total, blob: await rxImage(j, i), bulles: pages.find(p => p.i === i).bulles, textes }); if (!p.err) await rxPose(j, i, { st: 'ok', b64: p.b64, tranches: p.tranches, w: p.w, h: p.h, bulles: rxNom(p.bulles) }); } } }
  await rxSuivi(j, { fini: true, histoire, erreur }); }

async function rxUn(q) { const j = await lkApi('api/envois/un?' + rxQ(q), 'GET'); await rxPrepare(j); let suite = null;
  const paquet = l => { const t = l.map(() => null); let n = 0; const un = async () => { while (n < l.length) { const k = n++; await lkApi('api/envois/tour', 'GET').catch(() => {}); t[k] = await rxLire(j, l[k]).catch(e => ({ i: l[k], err: e?.msg || e?.message || String(e) })); } }; return Promise.all([un(), un()]).then(() => t); };
  const faites = new Set(); for (;;) { const neuf = await lkApi('api/envois/un?' + rxQ(q), 'GET').catch(() => null); if (!neuf) return; for (const i in neuf.pages) j.pages[i] ??= neuf.pages[i]; for (const i in neuf.pages) if (!faites.has(+i)) j.pages[i] = neuf.pages[i];
    const l = rxPretes(j).filter(i => !faites.has(i)); const a = suite ? suite.l : l.slice(0, 6); if (!a.length) break; const lues = await (suite?.p ?? paquet(a)); a.forEach(i => faites.add(i));
    // les bulles à cheval d'un webtoon ont besoin de la page d'avant, déjà traduite
    const b = j.mode === 'w' ? [] : rxPretes(j).filter(i => !faites.has(i)).slice(0, 6); suite = b.length ? { l: b, p: paquet(b) } : null; await rxPaquet(j, lues); }
  const fin = await lkApi('api/envois/un?' + rxQ(q), 'GET').catch(() => null); if (fin && !fin.fini && rxComplet(fin)) await rxFinir({ ...j, pages: fin.pages }); }

if (!rxSeul) (async () => { for (;;) { try { const l = (await lkApi('api/envois', 'GET')).filter(j => !j.fini), q = l.find(j => rxPretes(j).length) ?? l.find(rxComplet); if (q) await rxUn(q); else await rxDodo(1500); } catch (e) { console.error('relais', e); await rxDodo(e?.attendre ? 20000 : 4000); } } })();
