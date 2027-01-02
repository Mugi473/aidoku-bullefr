// --- Yomibulle PC : réglages et conversion demandés par l'application Windows. Ajoutée avant lecture.mjs.
// La conversion est celle de convert.mjs : ici, ses boutons sont remplacés par des demandes, et sa progression par un état à lire.
const atPolices = () => Object.entries(FONTS).map(([id, f]) => ({ id, nom: f.label, mienne: !!f.user })).sort((a, b) => b.mienne - a.mienne);
const atB64 = async b => { const u = new Uint8Array(await b.arrayBuffer()); let s = ''; for (let i = 0; i < u.length; i += 32768) s += String.fromCharCode(...u.subarray(i, i + 32768)); return btoa(s); };

// Un fichier choisi dans l'application n'est chargé qu'au moment de le lire
const atLire = async f => { if (Array.isArray(f)) return Promise.all(f.map(atLire)); if (!f.i) return f;
  const r = await rxFetch('api/convertir/fichier?i=' + f.i, { headers: H }); if (!r.ok) throw Error('fichier introuvable'); const v = new File([await r.blob()], f.name);
  Object.defineProperty(v, 'webkitRelativePath', { value: f.webkitRelativePath }); return v; };
let atelier = null;
function atConv() { if (atelier) return atelier; const A = atelier = { travail: false, arret: false, remplacer: false, message: '', fini: '', question: '' }, root = el('div'), barre = el('i'), texte = el('span');
  A.avance = () => A.travail ? Math.min(1, (parseFloat(barre.style.width) || 0) / 100) : 0; A.texte = () => texte.textContent;
  A.c = setupConvert({ $: q => ({ '#conv': root, '.bar i': barre, '#ptxt': texte })[q], el, H, TOKEN, clean, coll, lire: atLire, isMobile: () => false, DEVICE: () => '', setOut() {}, save: async () => {},
    toast: t => { A.message = t; }, exportDone: (d, h, p) => { A.fini = p.textContent; }, stopped: () => A.arret, begin() { A.travail = true; A.arret = false; barre.style.width = '0'; texte.textContent = ''; return true; }, end() { A.travail = false; },
    // des fichiers existent déjà : l'application pose la question, puis relance
    demander: t => { if (A.remplacer) return true; A.question = t; throw Error('question'); } });
  return A; }
const atVue = A => { A.c.check(); return { lecture: A.c.lit(), travail: A.travail, avance: A.avance(), texte: A.texte(), message: A.message, fini: A.fini, question: A.question, options: A.c.opt, ...A.c.bilan(),
  fichiers: A.c.items.map(x => { const [etat, ton] = A.c.state(x); return { id: A.c.num(x), nom: x.name, serie: x.serie, titre: x.title, pages: x.n, web: x.web, verrou: !!x.lock, mauvais: !!x.bad, entieres: [...x.off], etat, ton }; }) }; };

async function atConvertir(o) { const A = atConv(), c = A.c, x = o.id ? c.items.find(x => c.num(x) === o.id) : null; if (o.id && !x) throw { msg: 'Ce fichier n\'est plus dans la liste.' };
  if (o.q !== 'etat' && o.q !== 'arreter' && A.travail) throw { msg: 'Une conversion est en cours.' };
  switch (o.q) {
    case 'etat': break;
    case 'ajouter': A.message = A.fini = ''; c.add(o.fichiers.map(f => ({ i: f.i, name: f.nom, size: f.taille, webkitRelativePath: f.rel }))).catch(e => { A.message = e.message; }); break;
    case 'retirer': c.items.splice(c.items.indexOf(x), 1); break;
    case 'vider': c.items.length = 0; A.message = A.fini = ''; break;
    case 'serie': c.nommer(x, o.v); break;
    case 'titre': c.intituler(x, o.v); break;
    case 'web': c.setWeb(x, o.v); break;
    case 'option': c.opt[o.nom] = o.v; break;
    case 'passe': await c.ouvrir(x, o.v); break;
    case 'entiere': o.v ? x.off.add(o.page) : x.off.delete(o.page); if (x.st === 'ok') x.st = ''; break;
    case 'apercu': { const r = await c.apercu(x, o.de), l = []; for (const p of r.l) l.push({ i: p.i, b64: await atB64(p.blob) }); return { l, coupes: r.coupes, total: x.n }; }
    case 'lancer': A.question = A.message = A.fini = ''; A.remplacer = !!o.remplacer; c.go().catch(e => { if (!A.question) A.message = e.message; }); await rxDodo(50); break;
    case 'arreter': A.arret = true; break;
    default: throw { msg: 'demande inconnue' };
  }
  return atVue(A); }

const atPlus = {
  locaux: () => Object.entries(LOCAL).map(([id, [nom, info, taille]]) => ({ id, nom, info, taille })),
  async polices() { await userFonts; return atPolices(); },
  async 'police-ajoutee'(o) { await userFonts; const b = Uint8Array.from(atob(o.b64), c => c.charCodeAt(0)).buffer; await addFont(o.nom, b); return atPolices(); },
  async 'police-retiree'(o) { await userFonts; await dropFont(o.id); return atPolices(); },
  // police d'une série : sans choix, celle de l'original est reconnue
  async police(o) { await window.lecteur.pret(); await userFonts; if (o.v !== undefined) { const S = sget(o.serie); if (FONTS[o.v]) S.font = o.v; else delete S.font; saveSeries(); } return { choisie: series[skey(o.serie)]?.font || '', polices: atPolices() }; },
  convertir: atConvertir,
};
