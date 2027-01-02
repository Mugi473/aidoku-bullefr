import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/releve.dart';

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('releve'));
  tearDown(() => d.deleteSync(recursive: true));

  test('rien n’est écrit quand la mémoire est normale', () {
    Releve(File('${d.path}/app/memoire.txt'), () => 300 << 20).noter('bibliothèque');
    expect(File('${d.path}/app/memoire.txt').existsSync(), false);
  });

  test('une mémoire anormale est notée avec ce qui était affiché', () {
    final r = Releve(File('${d.path}/app/memoire.txt'), () => 1128 << 20);
    r.noter('lecteur');
    r.noter('fiche');
    final l = File('${d.path}/app/memoire.txt').readAsLinesSync();
    expect(l.length, 2);
    expect(l.first, allOf(contains('1128 Mo'), contains('lecteur')));
  });

  test('le fichier ne grossit pas sans fin : les plus récentes restent', () {
    var n = 600;
    final r = Releve(File('${d.path}/memoire.txt'), () => ++n << 20);
    for (var i = 0; i < 450; i++) {
      r.noter('x');
    }
    final l = File('${d.path}/memoire.txt').readAsLinesSync();
    expect(l.length, lessThanOrEqualTo(Releve.lignes));
    expect(l.last, contains('1050 Mo'));
  });
}
