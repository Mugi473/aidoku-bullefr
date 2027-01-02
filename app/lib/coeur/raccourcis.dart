// Raccourcis clavier : une seule table, pour que la liste des Paramètres dise toujours vrai.
import 'package:flutter/services.dart';

/// Une touche, avec Ctrl, Maj ou Alt. Un signe (« + ») est reconnu par ce qu'il écrit : sa place change selon le clavier.
class Touche {
  const Touche(this.id, {this.ctrl = false, this.maj = false, this.alt = false}) : signe = null;
  const Touche.signe(String s) : signe = s, id = 0, ctrl = false, maj = false, alt = false;
  final int id;
  final String? signe;
  final bool ctrl, maj, alt;

  static final _seules = {
    for (final k in [LogicalKeyboardKey.control, LogicalKeyboardKey.shift, LogicalKeyboardKey.alt, LogicalKeyboardKey.meta]) ...[k, ...LogicalKeyboardKey.expandSynonyms({k})],
    for (final k in [
      LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight, LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
      LogicalKeyboardKey.altGraph, LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight, LogicalKeyboardKey.capsLock, LogicalKeyboardKey.numLock,
    ]) k,
  };
  static final _signe = RegExp(r'^[^\sA-Za-z0-9\x00-\x1F\x7F]$');

  static Touche? de(KeyEvent e, {bool ctrl = false, bool maj = false, bool alt = false}) {
    if (_seules.contains(e.logicalKey)) return null;
    final c = e.character;
    final pave = e.logicalKey.keyId >= LogicalKeyboardKey.numpadEnter.keyId && e.logicalKey.keyId <= LogicalKeyboardKey.numpadEqual.keyId;
    if (!ctrl && !alt && !pave && c != null && _signe.hasMatch(c)) return Touche.signe(c);
    return Touche(e.logicalKey.keyId, ctrl: ctrl, maj: maj, alt: alt);
  }

  String get code => signe != null ? 's$signe' : '${ctrl ? 'C' : ''}${maj ? 'M' : ''}${alt ? 'A' : ''}$id';
  static Touche? lire(String s) {
    if (s.length == 2 && s[0] == 's') return Touche.signe(s[1]);
    final m = RegExp(r'^(C?)(M?)(A?)(\d+)$').firstMatch(s);
    return m == null ? null : Touche(int.parse(m[4]!), ctrl: m[1] != '', maj: m[2] != '', alt: m[3] != '');
  }

  static final _noms = {
    LogicalKeyboardKey.arrowLeft: '←', LogicalKeyboardKey.arrowRight: '→', LogicalKeyboardKey.arrowUp: '↑', LogicalKeyboardKey.arrowDown: '↓',
    LogicalKeyboardKey.space: 'Espace', LogicalKeyboardKey.escape: 'Échap', LogicalKeyboardKey.enter: 'Entrée', LogicalKeyboardKey.backspace: 'Retour arrière', LogicalKeyboardKey.delete: 'Suppr',
    LogicalKeyboardKey.pageDown: 'Page suiv.', LogicalKeyboardKey.pageUp: 'Page préc.', LogicalKeyboardKey.home: 'Début', LogicalKeyboardKey.end: 'Fin', LogicalKeyboardKey.tab: 'Tab', LogicalKeyboardKey.insert: 'Inser',
    LogicalKeyboardKey.numpadAdd: '+ (pavé)', LogicalKeyboardKey.numpadSubtract: '- (pavé)',
  };
  String get nom {
    if (signe != null) return signe!;
    final k = LogicalKeyboardKey.findKeyByKeyId(id), n = _noms[k] ?? (k?.keyLabel.isNotEmpty ?? false ? k!.keyLabel : 'Touche $id');
    return [if (ctrl) 'Ctrl', if (alt) 'Alt', if (maj) 'Maj', n].join(' + ');
  }

  @override
  bool operator ==(Object other) => other is Touche && other.code == code;
  @override
  int get hashCode => code.hashCode;
}

enum Geste {
  gauche('Page à gauche'),
  droite('Page à droite'),
  descendre('Descendre'),
  monter('Monter'),
  avancer('Avancer d’une page ou d’un écran'),
  reculer('Reculer d’une page ou d’un écran'),
  debut('Première page', une: true),
  fin('Dernière page', une: true),
  chapitreApres('Chapitre suivant', une: true),
  chapitreAvant('Chapitre précédent', une: true),
  agrandir('Agrandir'),
  reduire('Réduire'),
  pleinEcran('Plein écran', une: true),
  traduire('Traduire, ou revoir l’anglais', une: true),
  marquer('Marque-page', une: true),
  defiler('Défilement automatique', une: true),
  barres('Montrer ou cacher les barres', une: true),
  reglages('Réglages de lecture', une: true),
  fermer('Quitter le plein écran, puis le lecteur', une: true),
  bibliotheque('Bibliothèque', lecteur: false, une: true),
  historique('Historique', lecteur: false, une: true),
  parametres('Paramètres', lecteur: false, une: true),
  rechercher('Rechercher', lecteur: false, une: true),
  synchroniser('Synchroniser', lecteur: false, une: true),
  retour('Revenir en arrière', lecteur: false, une: true);

  const Geste(this.nom, {this.lecteur = true, this.une = false});
  final String nom;
  /// `une` : garder la touche appuyée ne recommence pas.
  final bool lecteur, une;
}

Touche _t(LogicalKeyboardKey k, {bool ctrl = false, bool maj = false}) => Touche(k.keyId, ctrl: ctrl, maj: maj);

final _depart = <Geste, List<Touche>>{
  Geste.gauche: [_t(LogicalKeyboardKey.arrowLeft)],
  Geste.droite: [_t(LogicalKeyboardKey.arrowRight)],
  Geste.descendre: [_t(LogicalKeyboardKey.arrowDown)],
  Geste.monter: [_t(LogicalKeyboardKey.arrowUp)],
  Geste.avancer: [_t(LogicalKeyboardKey.space), _t(LogicalKeyboardKey.pageDown)],
  Geste.reculer: [_t(LogicalKeyboardKey.space, maj: true), _t(LogicalKeyboardKey.pageUp)],
  Geste.debut: [_t(LogicalKeyboardKey.home)],
  Geste.fin: [_t(LogicalKeyboardKey.end)],
  Geste.chapitreApres: [_t(LogicalKeyboardKey.keyN), _t(LogicalKeyboardKey.arrowRight, ctrl: true)],
  Geste.chapitreAvant: [_t(LogicalKeyboardKey.keyP), _t(LogicalKeyboardKey.arrowLeft, ctrl: true)],
  Geste.agrandir: [const Touche.signe('+'), _t(LogicalKeyboardKey.numpadAdd)],
  Geste.reduire: [const Touche.signe('-'), _t(LogicalKeyboardKey.numpadSubtract)],
  Geste.pleinEcran: [_t(LogicalKeyboardKey.keyF), _t(LogicalKeyboardKey.f11)],
  Geste.traduire: [_t(LogicalKeyboardKey.keyT)],
  Geste.marquer: [_t(LogicalKeyboardKey.keyB)],
  Geste.defiler: [_t(LogicalKeyboardKey.keyA)],
  Geste.barres: [_t(LogicalKeyboardKey.keyH)],
  Geste.reglages: [_t(LogicalKeyboardKey.keyR)],
  Geste.fermer: [_t(LogicalKeyboardKey.escape)],
  Geste.bibliotheque: [_t(LogicalKeyboardKey.digit1, ctrl: true)],
  Geste.historique: [_t(LogicalKeyboardKey.digit2, ctrl: true)],
  Geste.parametres: [_t(LogicalKeyboardKey.digit3, ctrl: true)],
  Geste.rechercher: [_t(LogicalKeyboardKey.keyF, ctrl: true)],
  Geste.synchroniser: [_t(LogicalKeyboardKey.f5)],
  Geste.retour: [_t(LogicalKeyboardKey.escape)],
};

class Raccourcis {
  const Raccourcis(this._lire, this._garder);
  final String? Function(String) _lire;
  final void Function(String, String?) _garder;

  List<Touche> touches(Geste g) {
    final s = _lire(g.name);
    return s == null ? _depart[g]! : [for (final x in s.split(' ')) ?Touche.lire(x)];
  }

  Geste? trouver(bool lecteur, KeyEvent e, {bool ctrl = false, bool maj = false, bool alt = false}) {
    final t = Touche.de(e, ctrl: ctrl, maj: maj, alt: alt);
    return t == null ? null : Geste.values.where((g) => g.lecteur == lecteur && touches(g).contains(t)).firstOrNull;
  }

  /// Donne une touche à un geste. Rend celui qui la perd, s'il y en avait un.
  Geste? changer(Geste g, Touche t) {
    final avant = Geste.values.where((x) => x != g && x.lecteur == g.lecteur && touches(x).contains(t)).firstOrNull;
    if (avant != null) _garder(avant.name, touches(avant).where((x) => x != t).map((x) => x.code).join(' '));
    _garder(g.name, t.code);
    return avant;
  }

  bool get change => Geste.values.any((g) => _lire(g.name) != null);
  void remettre() {
    for (final g in Geste.values) {
      if (_lire(g.name) != null) _garder(g.name, null);
    }
  }
}
