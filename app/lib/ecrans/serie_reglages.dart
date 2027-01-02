// Ce que le traducteur doit savoir d'une série : lexique, personnages, tu ou vous, et police des bulles. Plus les polices ajoutées.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/fichiers.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'commun.dart';
import 'panneau.dart';

const _refaites = 'Les changements s’enregistrent quand tu fermes cette fenêtre, et les pages déjà traduites de la série seront refaites.';

Future<void> reglagesSerie(BuildContext c, String serie) => panneau(c, serie, ReglagesSerie(serie));

class ReglagesSerie extends StatelessWidget {
  const ReglagesSerie(this.serie, {super.key});
  final String serie;
  @override
  Widget build(BuildContext context) => groupe(context, 'Traduction de cette série', [
        lien(context, 'Lexique', () => panneau(context, 'Lexique', Lexique(serie)), icone: CupertinoIcons.book),
        lien(context, 'Personnages, tu ou vous', () => panneau(context, 'Personnages', Personnages(serie)), icone: CupertinoIcons.person_2),
        lien(context, 'Police des bulles', () => panneau(context, 'Police des bulles', PoliceSerie(serie)), icone: CupertinoIcons.textformat),
      ]);
}

// --- Lexique

class Lexique extends StatefulWidget {
  const Lexique(this.serie, {super.key});
  final String serie;
  @override
  State<Lexique> createState() => _Lexique();
}

class _Lexique extends State<Lexique> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  final lignes = <(TextEditingController, TextEditingController)>[];
  String avant = '';

  List<Map<String, String>> get termes => [
        for (final (a, b) in lignes)
          if (a.text.trim().isNotEmpty && b.text.trim().isNotEmpty) {'en': a.text.trim(), 'fr': b.text.trim()},
      ];

  void _ajouter(String en, String fr) => lignes.add((TextEditingController(text: en), TextEditingController(text: fr)));

  @override
  Future<void> lire() async {
    final v = await m.reglage('serie', {'serie': widget.serie});
    for (final t in v['termes'] as List) {
      _ajouter(t['en'] as String, t['fr'] as String);
    }
    avant = jsonEncode(termes);
  }

  Future<void> _garder() async {
    final t = termes;
    if (!pret || jsonEncode(t) == avant) return;
    try {
      await m.reglage('termes', {'serie': widget.serie, 'v': t});
      await m.revoir();
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(_garder());
    for (final (a, b) in lignes) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      groupe(context, widget.serie, [
        for (final (i, (a, b)) in lignes.indexed)
          Padding(
            key: ObjectKey(a),
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
            child: Row(children: [
              Expanded(child: champ(context, a, 'Anglais')),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Icon(CupertinoIcons.arrow_right, size: 14, color: context.gris)),
              Expanded(child: champ(context, b, 'Français')),
              oter(context, 'Retirer ${a.text}', () => setState(() => lignes.removeAt(i))),
            ]),
          ),
        geste(context, 'Ajouter un terme', () => setState(() => _ajouter('', '')), icone: CupertinoIcons.add),
      ], 'Noms, techniques, surnoms : la traduction indiquée est imposée dans toute la série. Pour garder un nom tel quel, écris-le pareil des deux côtés.\n\n$_refaites'),
      _Noms(widget.serie, () => [for (final (a, _) in lignes) a.text.trim()], (n) => setState(() {
            lignes.removeWhere((l) => l.$1.text.isEmpty && l.$2.text.isEmpty);
            _ajouter(n, n);
          })),
    ]);
  }
}

/// Noms qui reviennent dans les pages déjà lues de la série.
class _Noms extends StatefulWidget {
  const _Noms(this.serie, this.connus, this.ajouter);
  final String serie;
  final List<String> Function() connus;
  final ValueChanged<String> ajouter;
  @override
  State<_Noms> createState() => _NomsState();
}

class _NomsState extends State<_Noms> {
  List<String>? noms;
  bool cherche = false;

  Future<void> _chercher() async {
    setState(() => cherche = true);
    List<String> l;
    try {
      l = ((await Chez.moteur(context)!.reglage('noms', {'serie': widget.serie, 'sauf': widget.connus()}))['noms'] as List).cast<String>();
    } catch (_) {
      l = const [];
    }
    if (mounted) setState(() { noms = l; cherche = false; });
  }

  @override
  Widget build(BuildContext context) {
    final connus = {for (final n in widget.connus()) n.toLowerCase()}, l = [for (final n in noms ?? const <String>[]) if (!connus.contains(n.toLowerCase())) n];
    return groupe(context, 'Propositions', [
      for (final n in l) geste(context, n, () => widget.ajouter(n), icone: CupertinoIcons.add_circled),
      if (l.isEmpty) geste(context, cherche ? 'Recherche…' : 'Proposer des noms', cherche ? null : _chercher, icone: CupertinoIcons.search),
    ], noms?.isEmpty ?? false ? 'Aucun nom ne revient au moins deux fois dans les pages ouvertes de cette série.' : null);
  }
}

// --- Personnages

class _Personne {
  _Personne([String n = '', this.genre = '', String d = '']) : nom = TextEditingController(text: n), role = TextEditingController(text: d);
  final TextEditingController nom, role;
  String genre;
}

class _Relation {
  _Relation([this.a = '', this.b = '', this.t = 'tu']);
  String a, b, t;
}

const _genres = {'': 'Genre ?', 'h': 'Homme', 'f': 'Femme'};
const _liens = {'tu': 'se tutoie avec', 'vous': 'se vouvoie avec', 'va': 'vouvoie, est tutoyé par'};

class Personnages extends StatefulWidget {
  const Personnages(this.serie, {super.key});
  final String serie;
  @override
  State<Personnages> createState() => _Personnages();
}

class _Personnages extends State<Personnages> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  final gens = <_Personne>[], relations = <_Relation>[];
  String avant = '';

  List<String> get noms => {for (final p in gens) if (p.nom.text.trim().isNotEmpty) p.nom.text.trim()}.toList();

  Map<String, Object?> get valeurs {
    final n = noms.toSet();
    return {
      'v': [
        for (final p in gens)
          if (p.nom.text.trim().isNotEmpty) {'n': p.nom.text.trim(), 'g': p.genre, 'd': String.fromCharCodes(p.role.text.trim().runes.take(160))},
      ],
      'relations': [for (final r in relations) if (r.a != r.b && n.contains(r.a) && n.contains(r.b)) {'a': r.a, 'b': r.b, 't': r.t}],
    };
  }

  @override
  Future<void> lire() async {
    final v = await m.reglage('serie', {'serie': widget.serie});
    for (final p in v['persos'] as List) {
      gens.add(_Personne(p['n'] as String? ?? '', p['g'] as String? ?? '', p['d'] as String? ?? ''));
    }
    for (final r in v['relations'] as List) {
      relations.add(_Relation(r['a'] as String? ?? '', r['b'] as String? ?? '', r['t'] as String? ?? 'tu'));
    }
    avant = jsonEncode(valeurs);
  }

  Future<void> _garder() async {
    final v = valeurs;
    if (!pret || jsonEncode(v) == avant) return;
    try {
      await m.reglage('persos', {'serie': widget.serie, ...v});
      await m.revoir();
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(_garder());
    for (final p in gens) {
      p.nom.dispose();
      p.role.dispose();
    }
    super.dispose();
  }

  Widget _liste(String valeur, Map<String, String> l, ValueChanged<String> choisi) => Builder(
        builder: (c) => CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 36),
          onPressed: () => menu(c, [for (final e in l.entries) choix(e.value, () => setState(() => choisi(e.key)), icone: e.key == valeur ? CupertinoIcons.checkmark : null)]),
          child: Text(l[valeur] ?? (valeur.isEmpty ? 'Choisir' : valeur), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: context.accent)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    final qui = {for (final n in noms) n: n};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      groupe(context, widget.serie, [
        for (final p in gens)
          Padding(
            key: ObjectKey(p),
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
            child: Row(children: [
              Expanded(flex: 2, child: champ(context, p.nom, 'Nom', change: (_) => setState(() {}))),
              SizedBox(width: 96, child: _liste(p.genre, _genres, (v) => p.genre = v)),
              Expanded(flex: 3, child: champ(context, p.role, 'Rôle, façon de parler')),
              oter(context, 'Retirer ${p.nom.text}', () => setState(() => gens.remove(p))),
            ]),
          ),
        geste(context, 'Ajouter un personnage', () => setState(() => gens.add(_Personne())), icone: CupertinoIcons.add),
      ], 'L’anglais ne dit ni le genre, ni « tu » ou « vous ». Ces indications partent avec chaque page de la série vers Gemma, Gemini, ChatGPT ou Claude. DeepL n’utilise que le genre.'),
      _Noms(widget.serie, () => noms, (n) => setState(() {
            gens.removeWhere((p) => p.nom.text.isEmpty && p.role.text.isEmpty);
            gens.add(_Personne(n));
          })),
      groupe(context, 'Tu ou vous', [
        for (final r in relations)
          Padding(
            key: ObjectKey(r),
            padding: const EdgeInsets.fromLTRB(6, 6, 4, 6),
            child: Row(children: [
              Expanded(child: _liste(r.a, qui, (v) => r.a = v)),
              _liste(r.t, _liens, (v) => r.t = v),
              Expanded(child: _liste(r.b, qui, (v) => r.b = v)),
              oter(context, 'Retirer cette relation', () => setState(() => relations.remove(r))),
            ]),
          ),
        geste(context, 'Ajouter une relation', noms.length < 2 ? null : () => setState(() => relations.add(_Relation())), icone: CupertinoIcons.add),
      ], _refaites),
    ]);
  }
}

// --- Polices

typedef Police = ({String id, String nom, bool mienne});
List<Police> _polices(Object? l) => [for (final p in l! as List) (id: p['id'] as String, nom: p['nom'] as String, mienne: p['mienne'] as bool)];

class PoliceSerie extends StatefulWidget {
  const PoliceSerie(this.serie, {super.key});
  final String serie;
  @override
  State<PoliceSerie> createState() => _PoliceSerie();
}

class _PoliceSerie extends State<PoliceSerie> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  List<Police> polices = const [];
  String choisie = '';

  Future<void> _demander([String? v]) async {
    final r = await m.fonction('police', {'serie': widget.serie, 'v': ?v}) as Map;
    choisie = r['choisie'] as String;
    polices = _polices(r['polices']);
  }

  @override
  Future<void> lire() => _demander();

  Future<void> _choisir(String v) async {
    try {
      await _demander(v);
      await m.revoir();
    } catch (e) {
      if (mounted) await dire(context, 'La police n’a pas changé', raison(e));
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return groupe(context, widget.serie, [
      for (final p in [(id: '', nom: 'Comme l’original', mienne: false), ...polices])
        Survol(action: p.id == choisie ? null : () => _choisir(p.id), child: rang(p.nom, p.id == choisie ? Icon(CupertinoIcons.checkmark, size: 18, color: context.accent) : const SizedBox.shrink())),
    ], 'Les pages déjà traduites de la série seront refaites.');
  }
}

/// Polices ajoutées par l'utilisateur, pour toutes les séries.
class MesPolices extends StatefulWidget {
  const MesPolices({super.key});
  @override
  State<MesPolices> createState() => _MesPolices();
}

class _MesPolices extends State<MesPolices> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  List<Police> polices = const [];
  final soucis = <String>[];

  @override
  Future<void> lire() async => polices = _polices(await m.fonction('polices'));

  Future<void> _ajouter() async {
    soucis.clear();
    for (final c in await choisirFichiers('police')) {
      try {
        final f = File(c);
        if (f.lengthSync() > 20 << 20) throw const Refus('ce fichier est trop gros');
        polices = _polices(await m.fonction('police-ajoutee', {'nom': nomDe(c), 'b64': base64Encode(await f.readAsBytes())}));
      } catch (e) {
        soucis.add('${nomDe(c)} : ${raison(e)}');
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _retirer(Police p) async {
    if (!await confirmer(context, 'Retirer « ${p.nom} » ?', 'Les séries qui l’utilisent reprennent une police proche de l’original.', 'Retirer')) return;
    try {
      polices = _polices(await m.fonction('police-retiree', {'id': p.id}));
      await m.revoir();
    } catch (e) {
      soucis.add(raison(e));
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final s in soucis) rouge(context, s),
      groupe(context, 'Mes polices', [
        for (final p in polices)
          if (p.mienne) Padding(padding: const EdgeInsets.only(right: 4), child: rang(p.nom, oter(context, 'Retirer ${p.nom}', () => _retirer(p)))),
        geste(context, 'Ajouter une police', _ajouter, icone: CupertinoIcons.add),
      ], 'Fichiers TTF, OTF, WOFF ou WOFF2. Elles servent aussi à la reconnaissance automatique. S’il manque des accents, Comic Neue les remplace. Pour choisir la police d’une série, ouvre ses réglages de traduction depuis sa fiche.'),
    ]);
  }
}
