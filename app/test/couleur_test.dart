import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/ecrans/couleur.dart';

double contraste(Color a, Color b) {
  final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
  return x > y ? x / y : y / x;
}

void main() {
  test('sans choix, ou avec un choix abîmé : le rose de départ', () {
    expect(couleurTheme('rose'), rose);
    expect(couleurTheme('n’importe quoi'), rose);
    expect(couleurTheme('#12'), rose);
  });
  test('une couleur de la palette, et une couleur à soi qui se relit pareil', () {
    expect(couleurTheme('bleu'), palette['bleu']!.$2);
    expect(couleurTheme(enTexte(const Color(0xFF2F7FF0))), const Color(0xFF2F7FF0));
  });
  test('toujours lisible : texte blanc dessus, et sur fond noir ou blanc', () {
    final l = [for (final p in palette.values) p.$2, for (final x in [0xFFFFFFFF, 0xFF000000, 0xFFFFFF00, 0xFF0000FF, 0xFF00FF00]) couleurTheme(enTexte(Color(x)))];
    for (final c in l) {
      expect(contraste(c, const Color(0xFFFFFFFF)), greaterThan(2.2), reason: '$c');
      expect(contraste(c, const Color(0xFF000000)), greaterThan(2.2), reason: '$c');
    }
  });
}
