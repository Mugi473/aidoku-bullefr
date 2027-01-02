// Dialogue avec le moteur de traduction (dossier pc), un programme à part lancé seulement quand il sert.
// L'app dit ce qui est lu ; le moteur répond avec l'état de chaque page et le fichier de l'image traduite.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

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

/// Lance le programme. Il s'arrête de lui-même quand l'app se ferme, car son entrée se ferme aussi.
Future<Lien> lancerMoteur(String programme, String donnees, {required bool cpu}) async {
  final p = await Process.start(programme, ['--service'], environment: {'BULLEFR_DATA': donnees, 'YOMIBULLE_SEUL': '1', if (cpu) 'YOMIBULLE_CPU': '1'});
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
          unawaited(l.mort.then((_) => _mort()));
          if (_ferme) l.fermer();
          return l;
        } catch (_) {
          _lien = null;
          rethrow;
        }
      }();

  void _mort() {
    _lien = null;
    _envoyee = null;
    if (!_ferme && _voulue != null) Timer(pause, _envoyer);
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
        if (x.statusCode != 200) throw FormatException('refusé : ${x.statusCode}');
        return jsonDecode(t);
      } on IOException catch (_) {
        // une connexion gardée peut avoir été coupée entre deux demandes
        if (essai > 0 || _ferme) rethrow;
      }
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

  /// Ne garde que ce nombre d'octets de pages traduites, en commençant par effacer les plus anciennes.
  Future<void> rogner(int octets) => _ordre('POST', 'lecture/rogner?n=$octets');

  /// Un réglage du moteur a changé : il repart avec.
  void relancer() => _lien?.then((l) => l.fermer()).ignore();

  @override
  void dispose() {
    _ferme = true;
    relancer();
    _http.close(force: true);
    super.dispose();
  }
}
