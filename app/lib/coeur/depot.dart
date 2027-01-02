// Ce que l'app sait : séries, chapitres, avancée et marque-pages. Réunit iCloud, le relais du PC et les CBZ.
// Le fichier du PC ne contient que les changements faits sur le PC : ouvrir l'app n'écrit donc rien chez les autres appareils.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'cbz.dart';
import 'fichiers.dart';
import 'synchro.dart';

class Chapitre {
  const Chapitre({required this.id, required this.titre, this.chemin, this.surPC = true, this.date, this.lecture, this.marque = false});
  final String id, titre;
  final String? chemin;
  /// Faux : le fichier est encore dans iCloud, pas sur le disque.
  final bool surPC;
  final DateTime? date;
  final Lecture? lecture;
  final bool marque;
  bool get fini => lecture?.fini ?? false;
}

class Serie {
  const Serie({required this.source, required this.id, required this.titre, this.entree, required this.chapitres, required this.gardee, this.dossier, this.derniere = 0, this.ajout = 0});
  final String source, id, titre;
  final Entree? entree;
  final List<Chapitre> chapitres;
  final bool gardee;
  final String? dossier;
  final double derniere, ajout;
  bool get locale => source == 'local';
  List<String> get categories => entree?.categories ?? const [];
  int get nonLus => locale ? chapitres.where((c) => !c.fini).length : 0;
  String get cle => cleSerie(source, id);
}

typedef Passage = ({Lecture lecture, Serie serie, String titre});
typedef Appareil = ({String id, String nom, DateTime date});

class Depot extends ChangeNotifier {
  Depot({required String donnees, required this.drive, required this.cbzParDefaut})
      : _relais = Directory('$donnees/relais/synchro'),
        _app = Directory('$donnees/app') {
    _app.createSync(recursive: true);
    _reglages = _json('reglages.json');
    appareil = _reglages['appareil'] as String? ?? '';
    if (appareil.isEmpty) {
      final r = Random.secure();
      appareil = [for (var i = 0; i < 8; i++) r.nextInt(16).toRadixString(16)].join().toUpperCase();
      regler('appareil', appareil);
    }
    _lectures = lireListe(_texte('mes-avance.json'), 'records', Lecture.deJson);
    _entrees = lireListe(_texte('mes-bibliotheque.json'), 'entries', Entree.deJson);
    _marques = lireListe(_texte('mes-marques.json'), 'entries', Marque.deJson);
  }

  final String? drive;
  final String cbzParDefaut;
  final Directory _relais, _app;
  late String appareil;
  late Map<String, dynamic> _reglages;
  late List<Lecture> _lectures;
  late List<Entree> _entrees;
  late List<Marque> _marques;
  final _recus = <String, (String, String)>{};

  /// Séries de la bibliothèque, et toutes celles trouvées (même retirées, si leurs CBZ sont là).
  List<Serie> series = const [], toutes = const [];
  List<Passage> historique = const [];
  List<Appareil> appareils = const [];
  DateTime? derniereSynchro;
  String? erreur;
  bool pret = false;
  /// Pendant la lecture, rien n'est relu : le défilement passe d'abord.
  bool enLecture = false;

  T reglage<T>(String nom, T defaut) => _reglages[nom] is T ? _reglages[nom] as T : defaut;
  Future<void> regler(String nom, Object? v) async {
    _reglages[nom] = v;
    _ecrire(File('${_app.path}/reglages.json'), jsonEncode(_reglages));
    notifyListeners();
    if (nom == 'synchro' || nom == 'cbz') await relire();
  }

  bool get synchro => reglage('synchro', true);
  String get dossierCbz => reglage('cbz', cbzParDefaut);
  Directory get couvertures => Directory('${_app.path}/couvertures');
  /// Dossier partagé avec l'iPad : celui qui contient les fichiers « avance- ».
  Directory? partage;

  String _texte(String n) {
    final f = File('${_app.path}/$n');
    return f.existsSync() ? f.readAsStringSync() : '';
  }

  Map<String, dynamic> _json(String n) {
    try {
      return jsonDecode(_texte(n)) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  static void _ecrire(File f, String s) {
    final t = File('${f.path}.tmp')..writeAsStringSync(s, flush: true);
    t.renameSync(f.path);
  }

  Future<Directory?> _chercherPartage() async {
    if (drive == null || !Directory(drive!).existsSync()) return null;
    Future<bool> bon(Directory d) async {
      final y = Directory('${d.path}/Yomibulle');
      return y.existsSync() && await y.list().any((f) => nomDe(f.path).startsWith('avance-'));
    }

    final premiers = [await for (final d in Directory(drive!).list()) if (d is Directory && !nomDe(d.path).startsWith('.')) d];
    for (final d in [Directory(drive!), ...premiers]) {
      if (await bon(d)) return d;
    }
    for (final d in premiers.where((d) => nomDe(d.path) == 'Yomibulle')) {
      await for (final e in d.list()) {
        if (e is Directory && await bon(e)) return e;
      }
    }
    return null;
  }

  /// Fichiers des autres appareils, relus seulement s'ils ont changé.
  Future<List<String>> _autres(String genre) async {
    final r = <String>[];
    for (final d in [if (partage != null) Directory('${partage!.path}/Yomibulle'), _relais]) {
      if (!d.existsSync()) continue;
      await for (final f in d.list()) {
        final n = nomDe(f.path);
        if (f is! File || !n.startsWith('$genre-') || !n.endsWith('.json') || n.contains(appareil)) continue;
        try {
          final s = await f.stat(), t = '${s.modified.microsecondsSinceEpoch} ${s.size}';
          if (_recus[f.path]?.$1 != t) _recus[f.path] = (t, await f.readAsString().timeout(const Duration(seconds: 20)));
        } catch (e) {
          erreur = 'Un fichier d’iCloud n’a pas pu être lu.';
        }
        final recu = _recus[f.path];
        if (recu != null) r.add(recu.$2);
      }
    }
    return r;
  }

  /// Série → ses CBZ.
  Future<Map<String, (Directory, List<(File, FileStat)>)>> _dossiers(Directory? racine) async {
    final r = <String, (Directory, List<(File, FileStat)>)>{};
    if (racine == null || !racine.existsSync()) return r;
    await for (final d in racine.list()) {
      if (d is! Directory || nomDe(d.path).startsWith('.') || (racine == partage && nomDe(d.path) == 'Yomibulle')) continue;
      try {
        final l = [await for (final f in d.list()) if (f is File && RegExp(r'\.(cbz|zip)$', caseSensitive: false).hasMatch(f.path)) (f, await f.stat())];
        if (l.isNotEmpty) r[nomDe(d.path)] = (d, l..sort((a, b) => ordreNaturel(nomDe(a.$1.path), nomDe(b.$1.path))));
      } on FileSystemException catch (_) {}
    }
    return r;
  }

  Future<void>? _enCours;
  bool _encore = false;
  Future<void> relire() {
    if (_enCours != null) {
      _encore = true;
      return _enCours!;
    }
    return _enCours = () async {
      try {
        do {
          _encore = false;
          await _relire();
        } while (_encore);
      } finally {
        _enCours = null;
      }
    }();
  }

  Map<String, (Directory, List<(File, FileStat)>)> _nuage = {}, _ici = {};
  Set<String> _connues = {};

  Future<void> _relire() async {
    erreur = null;
    if (partage == null || !partage!.existsSync()) partage = await _chercherPartage();
    // synchronisation éteinte : ce qui était déjà arrivé reste
    final memoire = _json('recus.json');
    List<String> avant(String g) => [...(memoire[g] as List? ?? const []).cast<String>()];
    final a = synchro ? await _autres('avance') : avant('a'), b = synchro ? await _autres('bibliotheque') : avant('b'), m = synchro ? await _autres('marques') : avant('m');
    if (synchro) {
      final s = jsonEncode({'a': a, 'b': b, 'm': m});
      if (s != _texte('recus.json')) _ecrire(File('${_app.path}/recus.json'), s);
    }
    _nuage = await _dossiers(partage);
    _ici = await _dossiers(Directory(dossierCbz));
    final vus = <String, Appareil>{};
    for (final t in a) {
      try {
        final j = jsonDecode(t) as Map, id = j['device'] as String;
        final d = [for (final r in lireListe(t, 'records', Lecture.deJson)) r.date, if (j['asked'] is num) (j['asked'] as num).toDouble()].fold(0.0, max);
        if (vus[id] == null || deApple(d).isAfter(vus[id]!.date)) vus[id] = (id: id, nom: j['name'] as String? ?? vus[id]?.nom ?? 'Autre appareil', date: deApple(d));
      } catch (_) {}
    }
    appareils = vus.values.toList()..sort((x, y) => x.nom.compareTo(y.nom));
    _autresLectures = [for (final t in a) ...lireListe(t, 'records', Lecture.deJson)];
    _autresEntrees = [for (final t in b) ...lireListe(t, 'entries', Entree.deJson)];
    _autresMarques = [for (final t in m) ...lireListe(t, 'entries', Marque.deJson)];
    _connues = {for (final e in _autresEntrees) e.cle};
    _calculer();
    if (synchro) await _envoyer();
    derniereSynchro = synchro && erreur == null ? DateTime.now() : derniereSynchro;
    pret = true;
    notifyListeners();
  }

  List<Lecture> _autresLectures = [];
  List<Entree> _autresEntrees = [];
  List<Marque> _autresMarques = [];

  void _calculer() {
    final lectures = <String, Map<String, Lecture>>{};
    for (final l in fusionLectures([..._autresLectures, ..._lectures])) {
      (lectures[cleSerie(l.source, l.serie)] ??= {})[l.chapitre] = l;
    }
    final entrees = {for (final e in fusionEntrees([..._autresEntrees, ..._entrees])) e.cle: e};
    final marques = {for (final x in fusionMarques([..._autresMarques, ..._marques])) if (!x.retire) x.cle};
    final r = <Serie>[];
    Serie faire(String source, String id, Entree? e) {
      final l = lectures[cleSerie(source, id)] ?? const <String, Lecture>{};
      final nuage = source == 'local' ? _nuage[id] : null, ici = source == 'local' ? _ici[id] : null;
      final vus = <String>{};
      final chapitres = [
        for (final (f, s) in [...?ici?.$2, ...?nuage?.$2])
          if (vus.add(nomDe(f.path)))
            () {
              final n = nomDe(f.path);
              return Chapitre(id: n, titre: titreChapitre(n), chemin: f.path, surPC: surLeDisque(f.path), date: s.modified, lecture: l[n], marque: marques.contains('${cleSerie(source, id)}\u0001$n'));
            }(),
        if (source != 'local')
          for (final x in l.values) Chapitre(id: x.chapitre, titre: titreEnLigne(x.chapitre, source: source, serie: id) ?? 'Chapitre', surPC: false, lecture: x, marque: marques.contains(x.cle)),
      ]..sort((a, b) => source == 'local' ? ordreNaturel(a.id, b.id) : ordreNaturel(a.titre == 'Chapitre' ? a.id : a.titre, b.titre == 'Chapitre' ? b.id : b.titre));
      return Serie(
        source: source, id: id, titre: e?.titre ?? id, entree: e, chapitres: chapitres, gardee: !(e?.retire ?? false), dossier: (ici ?? nuage)?.$1.path,
        derniere: l.values.fold(0.0, (d, x) => max(d, x.date)),
        ajout: e?.date ?? chapitres.fold(0.0, (d, c) => c.date == null ? d : max(d, versApple(c.date!))),
      );
    }

    for (final e in entrees.values) {
      r.add(faire(e.source, e.serie, e));
    }
    for (final n in {..._nuage.keys, ..._ici.keys}) {
      if (!entrees.containsKey(cleSerie('local', n))) r.add(faire('local', n, null));
    }
    toutes = r;
    series = r.where((s) => s.gardee).toList();
    historique = [
      for (final s in r)
        for (final c in s.chapitres)
          if (c.lecture != null && c.lecture!.page >= 0) (lecture: c.lecture!, serie: s, titre: c.titre),
    ]..sort((a, b) => b.lecture.date.compareTo(a.lecture.date));
  }

  Serie? serie(String source, String id) => toutes.where((s) => s.source == source && s.id == id).firstOrNull;

  /// Les autres appareils ne connaissent pas une série qui n'est que sur le PC.
  bool _partagee(String source, String serie) => source != 'local' || _nuage.containsKey(serie) || _connues.contains(cleSerie(source, serie));

  Future<void> _envoyer() async {
    final e = [for (final x in _entrees) if (_partagee(x.source, x.serie)) x.versJson()];
    final m = [for (final x in _marques) if (_partagee(x.source, x.serie)) x.versJson()];
    await _envoyerAvance();
    await _poser('bibliotheque', e, {'version': 1, 'entries': e});
    await _poser('marques', m, {'version': 1, 'entries': m});
  }

  Future<void> _envoyerAvance() {
    final l = [for (final x in _lectures) if (_partagee(x.source, x.serie)) x.versJson()];
    return _poser('avance', l, {'version': 1, 'device': appareil, 'name': 'PC', 'records': l});
  }

  Future<void> _poser(String genre, List<Object> l, Map<String, Object> j) async {
    if (l.isEmpty) return;
    final s = jsonEncode(j), n = '$genre-$appareil.json';
    for (final d in [_relais, if (partage != null) Directory('${partage!.path}/Yomibulle')]) {
      try {
        final f = File('${d.path}/$n');
        if (f.existsSync() && await f.readAsString() == s) continue;
        d.createSync(recursive: true);
        final t = File('${f.path}.tmp');
        await t.writeAsString(s, flush: true);
        await t.rename(f.path);
      } on FileSystemException catch (_) {
        erreur = 'Un changement n’a pas pu être envoyé. Yomibulle réessaiera.';
      }
    }
  }

  double get _maintenant => versApple(DateTime.now());

  Future<void> _change() async {
    _ecrire(File('${_app.path}/mes-avance.json'), jsonEncode({'records': [for (final x in _lectures) x.versJson()]}));
    _ecrire(File('${_app.path}/mes-bibliotheque.json'), jsonEncode({'entries': [for (final x in _entrees) x.versJson()]}));
    _ecrire(File('${_app.path}/mes-marques.json'), jsonEncode({'entries': [for (final x in _marques) x.versJson()]}));
    _calculer();
    notifyListeners();
    if (synchro) await _envoyer();
  }

  Future<void> _entree(Serie s, {bool? retire, List<String>? categories}) {
    final e = (s.entree ?? Entree(source: s.source, serie: s.id, titre: s.titre, date: 0)).change(retire: retire, categories: categories, date: _maintenant);
    _entrees = [..._entrees.where((x) => x.cle != e.cle), e];
    return _change();
  }

  Future<void> garder(Serie s, bool oui) => _entree(s, retire: !oui);
  Future<void> ranger(Serie s, List<String> categories) => _entree(s, categories: [...categories]..sort());

  void _lecture(Lecture l) => _lectures = [..._lectures.where((x) => x.cle != l.cle), l];

  /// Page atteinte pendant la lecture. Rien n'est écrit tout de suite, pour ne pas gêner le défilement.
  void noter(Serie s, Chapitre c, {required int page, required int total, required bool fini}) => _lecture(Lecture(source: s.source, serie: s.id, chapitre: c.id, page: page, total: total, date: _maintenant, fini: fini));

  Future<void> _file = Future.value();
  /// Écrit l'avancée, sur le PC et pour les autres appareils, sans bloquer l'écran.
  Future<void> garderAvance() => _file = _file.then((_) async {
        final f = File('${_app.path}/mes-avance.json'), t = File('${f.path}.lecture');
        try {
          await t.writeAsString(jsonEncode({'records': [for (final x in _lectures) x.versJson()]}), flush: true);
          await t.rename(f.path);
          if (synchro) await _envoyerAvance();
        } on FileSystemException catch (_) {
          erreur = 'L’avancée n’a pas pu être écrite. Yomibulle réessaiera.';
        }
      });

  Future<void> finLecture() async {
    await _file;
    await _change();
  }

  Future<void> marquerLu(Serie s, List<Chapitre> c, bool oui) {
    for (final x in c) {
      _lecture(Lecture(source: s.source, serie: s.id, chapitre: x.id, page: oui ? -1 : 0, total: 0, date: _maintenant, fini: oui, retire: !oui));
    }
    return _change();
  }

  Future<void> marquer(Serie s, Chapitre c) {
    final m = Marque(source: s.source, serie: s.id, chapitre: c.id, date: _maintenant, retire: c.marque);
    _marques = [..._marques.where((x) => x.cle != m.cle), m];
    return _change();
  }

  Future<void> effacerHistorique(Passage p, {bool toute = false}) {
    _lecture(Lecture(source: p.lecture.source, serie: p.lecture.serie, chapitre: toute ? '*' : p.lecture.chapitre, page: 0, total: 0, date: _maintenant, retire: true));
    return _change();
  }

  Future<void> toutEffacer() {
    _lecture(Lecture(source: '*', serie: '*', chapitre: '*', page: 0, total: 0, date: _maintenant, retire: true));
    return _change();
  }

  String _empreinte = '';
  /// Un fichier d'un autre appareil vient-il d'arriver ?
  Future<bool> aBouge() async {
    if (!synchro) return false;
    final l = <String>[];
    for (final d in [if (partage != null) Directory('${partage!.path}/Yomibulle'), _relais]) {
      if (!d.existsSync()) continue;
      await for (final f in d.list()) {
        if (f is! File || !f.path.endsWith('.json') || f.path.contains(appareil)) continue;
        final s = await f.stat();
        l.add('${f.path} ${s.modified.microsecondsSinceEpoch} ${s.size}');
      }
    }
    final e = (l..sort()).join('|'), oui = _empreinte.isNotEmpty && e != _empreinte;
    _empreinte = e;
    return oui;
  }

  Future<({int ajoutes, int rates})> ajouter(List<String> fichiers) async {
    var ajoutes = 0, rates = 0;
    for (final c in fichiers) {
      final serie = serieDe(c).replaceAll(RegExp(r'[<>:"/\\|?*]'), ' ').replaceAll(RegExp(r'[. ]+$'), '').trim();
      final vers = File('$dossierCbz/${serie.isEmpty ? 'Sans nom' : serie}/${nomDe(c)}');
      if (vers.existsSync()) continue;
      final t = File('${vers.path}.copie');
      try {
        vers.parent.createSync(recursive: true);
        await File(c).copy(t.path);
        await t.rename(vers.path);
        ajoutes++;
      } on FileSystemException catch (_) {
        rates++;
        if (t.existsSync()) t.deleteSync();
      }
    }
    await relire();
    return (ajoutes: ajoutes, rates: rates);
  }
}
