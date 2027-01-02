// Convertir PDF, CBR, EPUB… en CBZ, rangés par série dans la bibliothèque. Le moteur lit, rogne et écrit ; cet écran montre sa liste.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/fichiers.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'cles.dart';
import 'commun.dart';
import 'panneau.dart';

final _connus = RegExp(r'\.(jpe?g|png|webp|gif|bmp|avif|cbz|zip|cbr|rar|cb7|7z|cbt|tar|epub|pdf)$', caseSensitive: false);

/// Ce qu'un dossier contient de lisible, avec la place de chaque fichier dedans.
List<Map<String, String>> fichiersDuDossier(String dossier) {
  final base = nomDe(dossier), d = Directory(dossier);
  return [
    for (final f in d.listSync(recursive: true, followLinks: false))
      if (f is File && _connus.hasMatch(f.path)) {'c': f.path, 'rel': '$base/${f.path.substring(d.path.length + 1).replaceAll(r'\', '/')}'},
  ];
}

typedef _Fichier = ({int id, String nom, String serie, String titre, int pages, bool web, bool verrou, bool mauvais, String etat, String ton});

class Convertir extends StatefulWidget {
  const Convertir({super.key});
  @override
  State<Convertir> createState() => _Convertir();
}

class _Convertir extends State<Convertir> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  late final depot = Chez.lire(context);
  Map<Object?, Object?> e = const {};
  List<_Fichier> fichiers = const [];
  Timer? tour;
  String? erreur;

  bool get travail => e['travail'] == true;
  bool get lecture => e['lecture'] == true;

  @override
  Future<void> lire() => _demander({'q': 'etat'});

  @override
  void dispose() {
    tour?.cancel();
    super.dispose();
  }

  Future<void> _demander(Map<String, Object?> o) async {
    final avant = travail, r = await m.fonction('convertir', o) as Map;
    e = r;
    fichiers = [
      for (final f in r['fichiers'] as List)
        (id: f['id'] as int, nom: f['nom'] as String, serie: f['serie'] as String, titre: f['titre'] as String, pages: f['pages'] as int, web: f['web'] as bool, verrou: f['verrou'] as bool, mauvais: f['mauvais'] as bool, etat: f['etat'] as String, ton: f['ton'] as String),
    ];
    if (avant && !travail) unawaited(depot.relire());
    tour?.cancel();
    if (mounted && (travail || lecture)) tour = Timer(const Duration(milliseconds: 400), () => _faire({'q': 'etat'}));
  }

  Future<void> _faire(Map<String, Object?> o) async {
    try {
      await _demander(o);
      erreur = null;
    } catch (x) {
      erreur = raison(x);
    }
    if (mounted) setState(() {});
  }

  Future<void> _choisir(bool dossier) async {
    final l = await choisirFichiers(dossier ? 'dossier' : 'convertir');
    if (l.isEmpty || !mounted) return;
    final f = dossier ? fichiersDuDossier(l.first) : [for (final c in l) {'c': c}];
    if (f.isEmpty) return dire(context, 'Rien à convertir', 'Ce dossier ne contient ni images, ni PDF, ni archives.');
    // lire un fichier resté dans iCloud le télécharge : c'est à dire avant
    final loin = f.where((x) => !surLeDisque(x['c']!)).length;
    if (loin > 0 && !await confirmer(context, 'Télécharger depuis iCloud ?', '$loin ${loin > 1 ? 'fichiers sont encore' : 'fichier est encore'} dans iCloud. Les convertir les télécharge sur ce PC.', 'Télécharger')) return;
    try {
      await _faire({'q': 'ajouter', 'fichiers': await m.demander('POST', 'convertir/fichiers', f)});
    } catch (x) {
      if (mounted) setState(() => erreur = raison(x));
    }
  }

  Future<void> _lancer([bool remplacer = false]) async {
    try {
      await m.demander('PUT', 'cbz/dossier', depot.dossierCbz);
    } catch (x) {
      if (mounted) setState(() => erreur = raison(x));
      return;
    }
    await _faire({'q': 'lancer', if (remplacer) 'remplacer': true});
    // la question vient d'un contrôle sur le disque : elle peut arriver un peu après
    for (var i = 0; i < 20 && mounted && !travail && _question.isEmpty && _dit.isEmpty && erreur == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await _faire({'q': 'etat'});
    }
    if (!mounted || remplacer || _question.isEmpty) return;
    if (await confirmer(context, 'Remplacer les CBZ déjà là ?', _question.replaceFirst(' Remplacer ?', '').replaceFirst(' dans tes exports', ' dans ta bibliothèque'), 'Remplacer')) await _lancer(true);
  }

  String get _question => e['question'] as String? ?? '';
  String get _dit => '${e['fini'] ?? ''}${e['message'] ?? ''}';

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    final n = e['prets'] as int, empeche = (e['sansNom'] as int) > 0 || (e['doubles'] as int) > 0, o = e['options'] as Map;
    Widget option(String nom, String cle) => rang(nom, CupertinoSwitch(value: o[cle] as bool, activeTrackColor: context.accent, onChanged: travail ? null : (v) => _faire({'q': 'option', 'nom': cle, 'v': v})));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (erreur != null) rouge(context, erreur!),
      if ((e['message'] as String).isNotEmpty) rouge(context, e['message'] as String),
      groupe(context, 'Fichiers', [
        geste(context, fichiers.isEmpty ? 'Choisir des fichiers' : 'Ajouter des fichiers', travail || lecture ? null : () => _choisir(false), icone: CupertinoIcons.doc_on_doc),
        geste(context, 'Choisir un dossier', travail || lecture ? null : () => _choisir(true), icone: CupertinoIcons.folder),
        if (fichiers.isNotEmpty) geste(context, 'Vider la liste', travail || lecture ? null : () => _faire({'q': 'vider'}), icone: CupertinoIcons.clear),
      ], lecture ? 'Lecture des fichiers…' : 'PDF, CBZ, ZIP, CBR, RAR, CB7, 7Z, CBT, TAR, EPUB, ou un dossier d’images. Plusieurs à la fois : les tomes et chapitres sont rangés par série dans ta bibliothèque. Les webtoons sont reconnus, leur bande n’est jamais coupée en haut ni en bas.'),
      for (final f in fichiers) _Ligne(f, travail, _faire, () => panneau(context, '${f.serie.isEmpty ? 'Sans titre' : f.serie}, ${f.titre}', Apercu(f.id, f.web)), key: ValueKey((f.id, f.serie, f.titre, f.verrou))),
      if (fichiers.isNotEmpty) ...[
        groupe(context, 'Réglages', [option('Rogner les marges quand une page en a', 'crop'), option('Retirer les pages blanches (sauf webtoons)', 'blank'), option('Retirer la couverture en double (sauf webtoons)', 'dup')]),
        if (travail)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Column(children: [
              Jauge((e['avance'] as num).toDouble()),
              const SizedBox(height: 8),
              Row(children: [Expanded(child: Text(e['texte'] as String, style: TextStyle(fontSize: 13, color: context.gris))), CupertinoButton(padding: const EdgeInsets.symmetric(horizontal: 10), onPressed: () => _faire({'q': 'arreter'}), child: Text('Arrêter', style: TextStyle(color: context.accent)))]),
              Text('Tu peux fermer cette fenêtre, la conversion continue.', style: TextStyle(fontSize: 13, color: context.gris)),
            ]),
          )
        else if (n > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: CupertinoButton(
              color: context.accent,
              onPressed: lecture || empeche ? null : _lancer,
              child: Text(n > 1 ? 'Convertir les $n fichiers' : 'Convertir', style: const TextStyle(color: CupertinoColors.white)),
            ),
          )
        else if ((e['fini'] as String).isNotEmpty)
          const Padding(padding: EdgeInsets.only(bottom: 18), child: Text('C’est converti. Tes CBZ sont dans la bibliothèque.', textAlign: TextAlign.center)),
      ],
    ]);
  }
}

class _Ligne extends StatefulWidget {
  const _Ligne(this.f, this.travail, this.faire, this.apercu, {super.key});
  final _Fichier f;
  final bool travail;
  final Future<void> Function(Map<String, Object?>) faire;
  final VoidCallback apercu;
  @override
  State<_Ligne> createState() => _LigneState();
}

class _LigneState extends State<_Ligne> {
  late final serie = TextEditingController(text: widget.f.serie), titre = TextEditingController(text: widget.f.titre), passe = TextEditingController();
  late final _champs = {'serie': (serie, FocusNode()), 'titre': (titre, FocusNode())};

  @override
  void initState() {
    super.initState();
    // un champ quitté est enregistré, comme avec la touche Entrée
    for (final MapEntry(:key, value: (c, n)) in _champs.entries) {
      n.addListener(() {
        if (!n.hasFocus && c.text != (key == 'serie' ? widget.f.serie : widget.f.titre)) unawaited(widget.faire({'q': key, 'id': widget.f.id, 'v': c.text}));
      });
    }
  }

  @override
  void dispose() {
    for (final (c, n) in _champs.values) {
      c.dispose();
      n.dispose();
    }
    passe.dispose();
    super.dispose();
  }

  Widget _champ(String cle, String vide) => Focus(
        focusNode: _champs[cle]!.$2,
        child: champ(context, _champs[cle]!.$1, vide, fini: (_) => _champs[cle]!.$2.unfocus()),
      );

  @override
  Widget build(BuildContext context) {
    final f = widget.f, ferme = f.mauvais || f.verrou;
    Widget bouton(String t, VoidCallback a) => CupertinoButton(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(0, 34), onPressed: widget.travail ? null : a, child: Text(t, style: TextStyle(fontSize: 14, color: widget.travail ? context.gris : context.accent)));
    return groupe(context, f.nom, [
      if (!f.mauvais) Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 4), child: IgnorePointer(ignoring: widget.travail, child: Row(children: [Expanded(flex: 3, child: _champ('serie', 'Série')), const SizedBox(width: 10), Expanded(flex: 2, child: _champ('titre', 'Tome 01'))]))),
      if (f.verrou)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(children: [Expanded(child: champ(context, passe, 'Mot de passe du PDF', cache: true, fini: (v) => widget.faire({'q': 'passe', 'id': f.id, 'v': v}))), bouton('Ouvrir', () => widget.faire({'q': 'passe', 'id': f.id, 'v': passe.text}))]),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
        child: Row(children: [
          Expanded(child: Text(f.etat, style: TextStyle(fontSize: 13, color: f.ton == 'ko' ? CupertinoColors.systemRed.resolveFrom(context) : context.gris))),
          if (!ferme) bouton(f.web ? 'Webtoon ✓' : 'Webtoon', () => widget.faire({'q': 'web', 'id': f.id, 'v': !f.web})),
          if (!ferme) bouton('Aperçu', widget.apercu),
          bouton('Retirer', () => widget.faire({'q': 'retirer', 'id': f.id})),
        ]),
      ),
    ]);
  }
}

/// La partie qui sera coupée est grisée. Un clic garde la page entière.
class Apercu extends StatefulWidget {
  const Apercu(this.id, this.web, {super.key});
  final int id;
  final bool web;
  @override
  State<Apercu> createState() => _Apercu();
}

class _Apercu extends State<Apercu> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  final pages = <({int i, Uint8List image})>[], entieres = <int>{};
  Map<Object?, Object?> coupes = const {};
  int vues = 0, total = 0;
  bool occupe = false;

  @override
  Future<void> lire() async {
    if (vues == 0) {
      final f = ((await m.fonction('convertir', {'q': 'etat'}) as Map)['fichiers'] as List).firstWhere((x) => x['id'] == widget.id);
      entieres.addAll((f['entieres'] as List).cast<int>());
    }
    final r = await m.fonction('convertir', {'q': 'apercu', 'id': widget.id, 'de': vues}) as Map;
    for (final p in r['l'] as List) {
      pages.add((i: p['i'] as int, image: base64Decode(p['b64'] as String)));
    }
    coupes = r['coupes'] as Map;
    total = r['total'] as int;
    vues += 12;
  }

  Future<void> _basculer(int i) async {
    final v = !entieres.contains(i);
    try {
      await m.fonction('convertir', {'q': 'entiere', 'id': widget.id, 'page': i, 'v': v});
      if (mounted) setState(() => v ? entieres.add(i) : entieres.remove(i));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Text(widget.web ? 'Les bandes grisées sur les côtés seront retirées, à la même largeur sur tout le chapitre.' : 'Les parties grisées seront retirées. Clique sur une page pour la garder entière.', style: TextStyle(color: context.gris)),
      ),
      Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
        for (final p in pages)
          GestureDetector(
            onTap: widget.web ? null : () => _basculer(p.i),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140, maxHeight: 260),
                child: CustomPaint(foregroundPainter: _Coupe(entieres.contains(p.i) ? null : coupes[widget.web ? 'bande' : '${p.i}'] as Map?), child: Image.memory(p.image, gaplessPlayback: true)),
              ),
              Text(entieres.contains(p.i) ? '${p.i + 1}, entière' : '${p.i + 1}', style: TextStyle(fontSize: 12, color: context.gris)),
            ]),
          ),
      ]),
      if (vues < total)
        CupertinoButton(
          onPressed: occupe
              ? null
              : () async {
                  setState(() => occupe = true);
                  await charger();
                  if (mounted) setState(() => occupe = false);
                },
          child: Text(occupe ? 'Analyse…' : 'Pages suivantes', style: TextStyle(color: context.accent)),
        ),
      const SizedBox(height: 14),
    ]);
  }
}

class _Coupe extends CustomPainter {
  const _Coupe(this.c);
  final Map<Object?, Object?>? c;
  @override
  void paint(Canvas canvas, Size s) {
    if (c == null) return;
    double v(String k) => (c![k] as num? ?? 0).toDouble();
    final dedans = Rect.fromLTRB(v('l') * s.width, v('t') * s.height, s.width * (1 - v('r')), s.height * (1 - v('b')));
    canvas.drawPath(Path.combine(PathOperation.difference, Path()..addRect(Offset.zero & s), Path()..addRect(dedans)), Paint()..color = const Color(0x99606068));
  }

  @override
  bool shouldRepaint(_Coupe a) => a.c != c;
}
