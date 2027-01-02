// Dialogue avec le moteur de traduction (dossier pc), un programme à part lancé seulement quand il sert.
// L'app dit ce qui est lu ; le moteur répond avec l'état de chaque page et le fichier de l'image traduite.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Le moteur a compris la demande, mais dit non. Son message est à montrer tel quel.
class Refus implements Exception {
  const Refus(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Ce qu'il faut dire d'une demande ratée.
String raison(Object e) => e is Refus ? e.message : 'Le moteur de traduction n’a pas répondu.';

/// Un moteur lancé. `mort` se termine s'il s'arrête.
class Lien {
  const Lien(this.adresse, this.jeton, this.fermer, this.mort);
  final String adresse, jeton;
  final void Function() fermer;
  final Future<void> mort;
}

class PageTraduite {
  const PageTraduite(this.etat, this.fichier, this.version, this.message);
  /// cours, ok, vide (sans texte) ou err.
  final String etat;
  final String? fichier, message;
  final int version;
  bool get finie => etat == 'ok' || etat == 'vide';
}

typedef Traducteur = ({String id, String nom, String service, bool payant, bool pret});

typedef AppareilRelie = ({String id, String nom, DateTime? vu});
typedef ChapitreRecu = ({String id, String dev, String nom, String serie, String chap, int faites, int total, bool fini, String etape});
typedef ChapitreGarde = ({String chap, int pages, int octets});
typedef SerieGardee = ({String serie, int pages, int octets, List<ChapitreGarde> chaps});

/// Où en est la liaison avec l'iPad et l'iPhone.
class Liaison {
  const Liaison({required this.ecoute, this.appareils = const [], this.recus = const []});
  /// Faux : un autre Yomibulle ouvert sur ce PC la tient.
  final bool ecoute;
  final List<AppareilRelie> appareils;
  final List<ChapitreRecu> recus;

  /// Un appareil ouvert demande du nouveau toutes les cinq secondes.
  static bool present(AppareilRelie a, [DateTime? maintenant]) => a.vu != null && (maintenant ?? DateTime.now()).difference(a.vu!).inSeconds < 30;
  bool get active => appareils.any(present);

  factory Liaison.lire(Map<Object?, Object?> j) => Liaison(
        ecoute: j['ecoute'] as bool,
        appareils: [for (final a in j['appareils'] as List) (id: a['id'] as String, nom: a['nom'] as String, vu: a['vu'] == 0 ? null : DateTime.fromMillisecondsSinceEpoch(a['vu'] as int))],
        recus: [
          for (final e in j['envois'] as List)
            (id: e['id'] as String, dev: e['dev'] as String, nom: e['nom'] as String, serie: e['serie'] as String, chap: e['chap'] as String, faites: e['faites'] as int, total: e['total'] as int, fini: e['fini'] as bool, etape: e['etape'] as String),
        ],
      );
}

/// Lance le programme. Il s'arrête de lui-même quand l'app se ferme, car son entrée se ferme aussi.
Future<Lien> lancerMoteur(String programme, String donnees, {required bool cpu, required int place}) async {
  final p = await Process.start(programme, ['--service'], environment: {'BULLEFR_DATA': donnees, 'YOMIBULLE_PLACE': '${place << 30}', if (cpu) 'YOMIBULLE_CPU': '1'});
  unawaited(p.stderr.drain<void>());
  final l = Completer<String>();
  p.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((x) => l.isCompleted ? null : l.complete(x), onDone: () => l.isCompleted ? null : l.completeError(const FormatException('arrêté')));
  final j = jsonDecode(await l.future.timeout(const Duration(seconds: 20))) as Map;
  return Lien(j['adresse'] as String, j['jeton'] as String, () => unawaited(p.stdin.close().catchError((_) {})), p.exitCode.then((_) {}));
}

class Traduction extends ChangeNotifier {
  Traduction(this._ouvrir, {this.pause = const Duration(seconds: 2)});
  final Future<Lien> Function() _ouvrir;
  final Duration pause;
  final _http = HttpClient()..findProxy = (_) => 'DIRECT';
  Future<Lien>? _lien;
  bool _garde = false;
  bool _ferme = false;

  /// Prévenu pour chaque page dont l'image a changé.
  void Function(String chapitre, int page)? change;
  var _pages = <String, Map<int, PageTraduite>>{};
  String? erreur;
  List<Traducteur> traducteurs = const [];
  Traducteur? choisi;

  /// Page d'un chapitre, à partir de 1.
  PageTraduite? page(String c, int i) => _pages[c]?[i];
  int faites(String c) => _pages[c]?.values.where((p) => p.finie).length ?? 0;

  Future<Lien> _moteur() => _lien ??= () async {
        try {
          final l = await _ouvrir();
          unawaited(l.mort.then((_) => _mort(l)));
          _actuel = l;
          if (_ferme) l.fermer();
          return l;
        } catch (_) {
          _lien = null;
          rethrow;
        }
      }();

  Lien? _actuel;

  /// Un moteur remplacé peut finir un chapitre reçu, puis s'arrêter plus tard : cela ne regarde plus l'app.
  void _mort(Lien l) {
    if (!identical(l, _actuel)) return;
    _oublier();
  }

  void _oublier() {
    _actuel = null;
    _lien = null;
    _envoyee = null;
    if (!_ferme && _voulue != null) Timer(pause, _envoyer);
    if (_garde) Timer(pause, garder);
  }

  /// Un appareil est relié : le moteur reste lancé tant que l'app est ouverte, pour lui répondre.
  void garder() {
    _garde = true;
    if (_ferme || _lien != null) return;
    unawaited(_moteur().then<void>((_) {}, onError: (_) => Timer(const Duration(seconds: 30), garder)));
  }

  Future<Object?> _demande(String methode, String chemin, [Object? corps]) async {
    final l = await _moteur();
    for (var essai = 0;; essai++) {
      try {
        final r = await _http.openUrl(methode, Uri.parse('${l.adresse}/api/$chemin'));
        r.headers.set('X-Token', l.jeton);
        if (corps != null) {
          final b = utf8.encode(jsonEncode(corps));
          r.contentLength = b.length;
          r.add(b);
        }
        final x = await r.close(), t = await utf8.decodeStream(x);
        if (x.statusCode != 200) throw _refus(x.statusCode, t);
        return jsonDecode(t);
      } on IOException catch (_) {
        // une connexion gardée peut avoir été coupée entre deux demandes
        if (essai > 0 || _ferme) rethrow;
      }
    }
  }

  static Exception _refus(int code, String t) {
    try {
      return Refus((jsonDecode(t) as Map)['msg'] as String);
    } catch (_) {
      return FormatException('refusé : $code');
    }
  }

  /// Une demande des écrans de réglages. Lève un [Refus] si le moteur dit non.
  Future<Object?> demander(String methode, String chemin, [Object? corps]) => _demande(methode, chemin, corps);

  /// Une fonction de la page cachée.
  Future<Object?> fonction(String f, [Object? o]) async {
    final r = await _appel(f, o);
    if (r case {'err': final String e}) throw Refus(e);
    return r;
  }

  Future<Map<Object?, Object?>> reglage(String q, [Map<String, Object?> o = const {}]) async => await fonction('reglage', {'q': q, ...o}) as Map;

  /// Un réglage qui compte pour les pages a changé : celles du chapitre ouvert sont revues.
  Future<void> revoir() async {
    try {
      await demander('POST', 'lecture/regler');
    } catch (_) {}
  }

  /// Une réponse longue, ligne par ligne. Ne plus l'écouter arrête le travail.
  Stream<Map<Object?, Object?>> flux(String methode, String chemin) async* {
    final l = await _moteur(), r = await _http.openUrl(methode, Uri.parse('${l.adresse}/api/$chemin'));
    r.headers.set('X-Token', l.jeton);
    final x = await r.close();
    if (x.statusCode != 200) throw _refus(x.statusCode, await utf8.decodeStream(x));
    await for (final t in x.transform(utf8.decoder).transform(const LineSplitter())) {
      if (t.trim().isNotEmpty) yield jsonDecode(t) as Map;
    }
  }

  // --- Ce qui est lu

  static const _rien = {'chaps': <Object>[]};
  Map<String, Object?>? _voulue, _envoyee;
  bool _occupe = false, _suit = false;

  /// Ce que le lecteur montre. Rien : il est fermé, ou la traduction est éteinte.
  void lire(Map<String, Object?>? l) {
    if (l == null && _voulue == null) return;
    _voulue = l;
    if (l == null) {
      _pages = {};
      erreur = null;
    }
    unawaited(_envoyer());
  }

  Future<void> _envoyer() async {
    if (_occupe || _ferme) return;
    _occupe = true;
    try {
      // seule la dernière demande compte
      while (!_ferme && !identical(_voulue ?? _rien, _envoyee)) {
        final v = _voulue ?? _rien;
        await _demande('PUT', 'lecture', v);
        _envoyee = v;
        if (_voulue != null) unawaited(_suivre());
      }
    } catch (_) {
      if (_lien == null && _voulue != null) _dire('Le moteur de traduction ne démarre pas.');
      if (_voulue != null && !_ferme) Timer(pause, _envoyer);
    } finally {
      _occupe = false;
    }
  }

  void _dire(String? m) {
    if (_ferme || m == erreur) return;
    erreur = m;
    notifyListeners();
  }

  Future<void> _suivre() async {
    if (_suit) return;
    _suit = true;
    Object v = 0;
    try {
      while (!_ferme && _voulue != null) {
        final e = await _demande('GET', 'lecture/etat?v=$v') as Map;
        if (_ferme || _voulue == null) break;
        v = e['v'] as Object;
        _poser(e);
      }
    } catch (_) {
      if (!_ferme && _voulue != null) {
        Timer(pause, () {
          _envoyee = null;
          unawaited(_envoyer());
        });
      }
    } finally {
      _suit = false;
    }
  }

  void _poser(Map<Object?, Object?> e) {
    final avant = _pages;
    _pages = {
      for (final MapEntry(:key, :value) in (e['pages'] as Map).entries)
        key as String: {for (final p in (value as Map).entries) int.parse(p.key as String): PageTraduite(p.value['st'] as String, p.value['f'] as String?, p.value['v'] as int? ?? 0, p.value['msg'] as String?)},
    };
    erreur = (e['erreur'] as Map?)?['msg'] as String?;
    notifyListeners();
    for (final c in _pages.entries) {
      for (final p in c.value.entries) {
        final a = avant[c.key]?[p.key];
        if (p.value.fichier != a?.fichier || p.value.fichier != null && p.value.version != a?.version) change?.call(c.key, p.key);
      }
    }
  }

  // --- Boutons

  Future<void> _ordre(String methode, String chemin) async {
    try {
      await _demande(methode, chemin);
    } catch (_) {}
  }

  Future<void> refaire(String c, int i) => _ordre('POST', 'lecture/refaire?c=${Uri.encodeQueryComponent(c)}&i=$i');
  /// Une série traduite va sans doute être lue : le traducteur se charge en avance.
  Future<void> chauffer() => _ordre('POST', 'lecture/chauffe');
  Future<void> reessayer() => _ordre('POST', 'lecture/reessayer');

  Future<Object?> _appel(String f, [Object? o]) => _demande('POST', 'lecture/appel', {'F': f, 'O': o});

  Future<void> charger() async {
    try {
      final e = await _appel('etat') as Map;
      traducteurs = [
        for (final x in e['traducteurs'] as List) (id: x['id'] as String, nom: x['nom'] as String, service: x['service'] as String? ?? '', payant: x['payant'] as bool? ?? false, pret: x['cle'] as bool? ?? false),
      ];
      choisi = traducteurs.where((x) => x.id == e['choisi']).firstOrNull;
      if (!_ferme) notifyListeners();
    } catch (_) {
      _dire('Le moteur de traduction ne démarre pas.');
    }
  }

  Future<void> choisir(String id) async {
    try {
      if (await _appel('choisir', id) != true) return;
      await _demande('POST', 'lecture/regler');
    } catch (_) {}
    await charger();
  }

  Future<({int octets, int pages})?> place() async {
    try {
      final p = await _demande('GET', 'lecture/place') as Map;
      return (octets: p['octets'] as int, pages: p['pages'] as int);
    } catch (_) {
      return null;
    }
  }

  Future<void> toutEffacer() => _ordre('POST', 'lecture/rogner?n=0');

  /// Place maximum des pages gardées, zéro : sans limite. Les plus anciennes partent si elle est dépassée.
  Future<void> limiter(int octets) => _ordre('PUT', 'lecture/place?n=$octets');

  Future<List<SerieGardee>> gardees() async {
    try {
      return [
        for (final s in await _demande('GET', 'reserve') as List)
          (serie: s['serie'] as String, pages: s['pages'] as int, octets: s['octets'] as int, chaps: [for (final c in s['chaps'] as List) (chap: c['chap'] as String, pages: c['pages'] as int, octets: c['octets'] as int)]),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Sans chapitre : toute la série.
  Future<void> effacer(String serie, [String? chap]) async {
    try {
      await _demande('POST', 'reserve/effacer', {'Serie': serie, 'Chap': ?chap});
    } catch (_) {}
  }

  /// Phrases déjà traduites, resservies sans rien redemander.
  Future<int?> textes() async {
    try {
      return (await _appel('reglage', {'q': 'cles'}) as Map)['memoire'] as int?;
    } catch (_) {
      return null;
    }
  }

  Future<void> oublierTextes() async {
    try {
      await _appel('reglage', {'q': 'memoire'});
    } catch (_) {}
  }

  // --- Liaison avec l'iPad et l'iPhone

  Future<Liaison?> liaison() async {
    try {
      return Liaison.lire(await _demande('GET', 'liaison') as Map);
    } catch (_) {
      return null;
    }
  }

  /// Le contenu du QR code. Il vaut dix minutes, ou jusqu'à [finirCode].
  Future<({String id, String code})?> nouveauCode() async {
    garder();
    try {
      final j = await _demande('POST', 'link') as Map;
      return (id: j['id'] as String, code: j['code'] as String);
    } catch (_) {
      return null;
    }
  }

  Future<void> finirCode() => _ordre('DELETE', 'link');
  Future<void> delier(String id) => _ordre('DELETE', 'link?i=$id');
  Future<void> rendre(ChapitreRecu c) => _ordre('DELETE', 'envois?d=${c.dev}&j=${c.id}');

  /// Un réglage du moteur a changé : il repart avec.
  void relancer() {
    final l = _lien;
    if (l == null) return;
    l.then((l) => l.fermer()).ignore();
    _oublier();
  }

  @override
  void dispose() {
    _ferme = true;
    _garde = false;
    relancer();
    _http.close(force: true);
    super.dispose();
  }
}
