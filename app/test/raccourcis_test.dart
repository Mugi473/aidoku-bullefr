import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/raccourcis.dart';

KeyEvent e(LogicalKeyboardKey k, [String? c]) => KeyDownEvent(physicalKey: PhysicalKeyboardKey.keyA, logicalKey: k, character: c, timeStamp: Duration.zero);

void main() {
  late Map<String, String> garde;
  late Raccourcis r;
  setUp(() {
    garde = {};
    r = Raccourcis((n) => garde[n], (n, v) => v == null ? garde.remove(n) : garde[n] = v);
  });
  Geste? lu(LogicalKeyboardKey k, {String? c, bool ctrl = false, bool maj = false}) => r.trouver(true, e(k, c), ctrl: ctrl, maj: maj);

  test('touches de départ', () {
    expect(lu(LogicalKeyboardKey.arrowLeft), Geste.gauche);
    expect(lu(LogicalKeyboardKey.arrowLeft, ctrl: true), Geste.chapitreAvant);
    expect(lu(LogicalKeyboardKey.space, c: ' '), Geste.avancer);
    expect(lu(LogicalKeyboardKey.space, c: ' ', maj: true), Geste.reculer);
    expect(lu(LogicalKeyboardKey.equal, c: '+', maj: true), Geste.agrandir, reason: 'le + du clavier français');
    expect(lu(LogicalKeyboardKey.digit6, c: '-'), Geste.reduire);
    expect(r.trouver(false, e(LogicalKeyboardKey.keyF, 'f'), ctrl: true), Geste.rechercher);
    expect(r.trouver(false, e(LogicalKeyboardKey.keyF, 'f')), null, reason: 'F seul ne sert que dans le lecteur');
  });
  test('deux gestes n’ont jamais la même touche au départ', () {
    for (final lecteur in [true, false]) {
      final t = [for (final g in Geste.values) if (g.lecteur == lecteur) ...r.touches(g)];
      expect(t.length, t.toSet().length);
    }
  });
  test('changer une touche, la reprendre à un autre geste, tout remettre', () {
    final n = Touche.de(e(LogicalKeyboardKey.keyB, 'b'))!;
    expect(r.changer(Geste.pleinEcran, n), Geste.marquer);
    expect(lu(LogicalKeyboardKey.keyB, c: 'b'), Geste.pleinEcran);
    expect(lu(LogicalKeyboardKey.keyF, c: 'f'), null);
    expect(r.touches(Geste.marquer), isEmpty);
    expect(r.changer(Geste.rechercher, n), null, reason: 'le lecteur et le reste de l’app sont séparés');
    r.remettre();
    expect(garde, isEmpty);
    expect(lu(LogicalKeyboardKey.keyB, c: 'b'), Geste.marquer);
  });
  test('une touche seule de Ctrl, Maj ou Alt n’est pas un raccourci', () {
    expect(Touche.de(e(LogicalKeyboardKey.controlLeft)), null);
    expect(Touche.de(e(LogicalKeyboardKey.shiftRight)), null);
  });
  test('noms lisibles, gardés puis relus pareils', () {
    String nom(LogicalKeyboardKey k, {String? c, bool ctrl = false, bool maj = false}) => Touche.de(e(k, c), ctrl: ctrl, maj: maj)!.nom;
    expect(nom(LogicalKeyboardKey.arrowRight, ctrl: true), 'Ctrl + →');
    expect(nom(LogicalKeyboardKey.space, c: ' ', maj: true), 'Maj + Espace');
    expect(nom(LogicalKeyboardKey.keyN, c: 'n'), 'N');
    expect(nom(LogicalKeyboardKey.equal, c: '+', maj: true), '+');
    for (final g in Geste.values) {
      for (final t in r.touches(g)) {
        expect(Touche.lire(t.code), t);
        expect(t.nom, isNotEmpty);
      }
    }
    expect(Touche.lire('abîmé'), null);
  });
}
