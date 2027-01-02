// Une lecture en cours : chapitres ouverts, page atteinte, avancée gardée.
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cbz.dart';
import 'depot.dart';

class ChapitreOuvert {
  ChapitreOuvert(this.rang, this.chapitre, List<(PageCbz, int, int)> l)
      : pages = [for (final p in l) p.$1],
        tailles = [for (final p in l) (p.$2, p.$3)];
  final int rang;
  final Chapitre chapitre;
  final List<PageCbz> pages;
  final List<(int, int)> tailles;
  int get total => pages.length;
}

class Seance extends ChangeNotifier {
  Seance(this.depot, this.serie) : chapitres = serie.chapitres;
  final Depot depot;
  final Serie serie;
  final List<Chapitre> chapitres;
  final _ouverts = <int, Future<ChapitreOuvert>>{};
  final _vus = <int, ({int page, bool fini})>{};
  Timer? _bientot;
  bool _change = false;

  ChapitreOuvert? ouvert;
  /// Première page visible, à partir de 0.
  int page = 0;
  /// Dernière page visible.
  int fin = 0;

  Future<ChapitreOuvert> ouvrir(int r) => _ouverts[r] ??= () async {
        try {
          final c = chapitres[r], l = await ouvrirCbz(c.chemin!);
          if (l.isEmpty) throw const FormatException('Ce CBZ ne contient aucune image.');
          return ChapitreOuvert(r, c, l);
        } catch (_) {
          unawaited(_ouverts.remove(r));
          rethrow;
        }
      }();

  bool _fini(int r) => _vus[r]?.fini ?? chapitres[r].fini;

  /// Page où reprendre. Un chapitre fini se relit depuis le début.
  int depart(int r) {
    final v = _vus[r];
    if (v != null) return v.fini ? 0 : v.page;
    final l = chapitres[r].lecture;
    return l == null || l.fini || l.page < 1 ? 0 : l.page - 1;
  }

  /// Chapitre d'à côté : 1 pour le suivant, -1 pour le précédent.
  int? voisin(int r, int sens) {
    final saute = depot.reglage('lecteur.sauter', false);
    for (var i = r + sens; i >= 0 && i < chapitres.length; i += sens) {
      if (!saute || !_fini(i)) return i;
    }
    return null;
  }

  /// Pages à l'écran. La dernière du chapitre le termine.
  void vu(ChapitreOuvert o, int premiere, int derniere) {
    final bouge = ouvert != o || page != premiere || fin != derniere, avant = _vus[o.rang];
    ouvert = o;
    page = premiere;
    fin = derniere;
    final fini = _fini(o.rang) || derniere >= o.total - 1;
    if (avant?.page != premiere || avant?.fini != fini) {
      // rester sur la première page d'un chapitre jamais ouvert ne compte pas comme une lecture
      if (premiere > 0 || fini || avant != null || o.chapitre.lecture != null) {
        _vus[o.rang] = (page: premiere, fini: fini);
        depot.noter(serie, o.chapitre, page: premiere + 1, total: o.total, fini: fini);
        _change = true;
        _bientot ??= Timer(const Duration(seconds: 3), garder);
      }
    }
    if (bouge) notifyListeners();
  }

  Future<void> garder() async {
    _bientot?.cancel();
    _bientot = null;
    if (!_change) return;
    _change = false;
    await depot.garderAvance();
  }

  Future<void> fermer() async {
    _bientot?.cancel();
    _bientot = null;
    final c = _change || _vus.isNotEmpty;
    _change = false;
    if (c) await depot.finLecture();
  }
}
