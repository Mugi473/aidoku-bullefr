// Pages gardées en mémoire : celles à l'écran et les suivantes. Le reste est jeté.
import 'dart:async';

import 'package:flutter/foundation.dart';

class Tampon<K, T> extends ChangeNotifier {
  Tampon(this._charger, this._jeter, {this.ensemble = 2});
  final Future<T> Function(K page, int largeur) _charger;
  final void Function(T) _jeter;
  final int ensemble;
  final _la = <K, (int, T)>{};
  final _cours = <K>{};
  final _erreurs = <K, Object>{};
  /// Changées pendant leur chargement : à relire.
  final _perimees = <K>{};
  List<(K, int)> _voulues = const [];
  bool _ferme = false;

  T? operator [](K k) => _la[k]?.$2;
  Object? erreur(K k) => _erreurs[k];

  /// Pages à garder, la plus pressée d'abord, avec leur largeur en pixels.
  void vouloir(List<(K, int)> l) {
    _voulues = l;
    final k = {for (final x in l) x.$1};
    _erreurs.removeWhere((x, _) => !k.contains(x));
    for (final x in _la.keys.toList()) {
      if (!k.contains(x)) _jeter(_la.remove(x)!.$2);
    }
    _suite();
  }

  void reessayer(K k) {
    _erreurs.remove(k);
    _suite();
  }

  /// Un réglage change toutes les pages : elles sont refaites, les anciennes restent visibles en attendant.
  void refaire() {
    ({..._la.keys, ..._cours}).forEach(_perimer);
    _suite();
  }

  /// Une seule page a changé.
  void refaireUne(K k) {
    _erreurs.remove(k);
    _perimer(k);
    _suite();
  }

  void _perimer(K k) {
    if (_cours.contains(k)) _perimees.add(k);
    final a = _la[k];
    if (a != null) _la[k] = (-1, a.$2);
  }

  void _suite() {
    for (final (k, l) in _voulues) {
      if (_cours.length >= ensemble) return;
      if (_cours.contains(k) || _erreurs.containsKey(k) || _la[k]?.$1 == l) continue;
      unawaited(_lancer(k, l));
    }
  }

  Future<void> _lancer(K k, int l) async {
    _cours.add(k);
    try {
      final t = await _charger(k, l);
      if (_ferme || !_voulues.any((x) => x.$1 == k)) {
        _jeter(t);
      } else {
        final avant = _la[k];
        _la[k] = (_perimees.contains(k) ? -1 : l, t);
        if (avant != null) _jeter(avant.$2);
      }
    } catch (e) {
      if (!_perimees.contains(k)) _erreurs[k] = e;
    }
    _cours.remove(k);
    _perimees.remove(k);
    if (_ferme) return;
    notifyListeners();
    _suite();
  }

  @override
  void dispose() {
    _ferme = true;
    for (final x in _la.values) {
      _jeter(x.$2);
    }
    _la.clear();
    super.dispose();
  }
}
