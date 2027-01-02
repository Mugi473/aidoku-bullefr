import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/coeur/synchro.dart';
import 'package:yomibulle/ecrans/bibliotheque.dart';
import 'package:yomibulle/ecrans/commun.dart';

Lecture l(double d, {bool fini = false}) => Lecture(source: 'local', serie: 's', chapitre: 'c', page: 1, total: 9, date: d, fini: fini);
Serie s(String t, List<Lecture?> c) => Serie(source: 'local', id: t, titre: t, gardee: true, chapitres: [for (final (i, x) in c.indexed) Chapitre(id: '$i', titre: '$i', lecture: x)]);

void main() {
  test('titres triés comme on les lit', () {
    expect(trier([s('Tome 10', []), s('tome 2', [])], 'titre').map((x) => x.titre), ['tome 2', 'Tome 10']);
  });
  test('chapitre à ouvrir', () {
    expect(prochain(s('a', [null, null]))!.id, '0');
    expect(prochain(s('a', [l(1, fini: true), l(2), null]))!.id, '1');
    expect(prochain(s('a', [null, l(2, fini: true), null]))!.id, '2');
    expect(prochain(s('a', [null, l(2, fini: true)]))!.id, '0');
    expect(prochain(s('a', [l(1, fini: true)])), null);
    expect(prochain(s('a', [])), null);
  });
  test('jours, même au changement d’heure', () {
    final n = DateTime(2027, 3, 29, 0, 30);
    expect(jour(DateTime(2027, 3, 28, 23, 50), n), 'Hier');
    expect(jour(DateTime(2027, 3, 26), n), 'Il y a 3 jours');
    expect(jour(DateTime(2027, 1, 2), n), '02/01/2027');
  });
}
