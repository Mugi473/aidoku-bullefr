import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/cbz.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/coeur/mise_en_page.dart';
import 'package:yomibulle/coeur/seance.dart';
import 'package:yomibulle/coeur/synchro.dart';
import 'package:yomibulle/coeur/tampon.dart';

List<int> be(int n, int o) => [for (var i = o - 1; i >= 0; i--) n >> 8 * i & 255];
List<int> le(int n, int o) => be(n, o).reversed.toList();
Uint8List png(int l, int h) => Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10, ...be(13, 4), ...ascii.encode('IHDR'), ...be(l, 4), ...be(h, 4), 8, 2, 0, 0, 0]);
Uint8List jpg(int l, int h, [int exif = 10]) => Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, ...be(exif + 2, 2), ...List.filled(exif, 0xC0), 0xFF, 0xC2, ...be(17, 2), 8, ...be(h, 2), ...be(l, 2), 3]);

/// Un CBZ : chaque page rangée telle quelle, ou compressée.
Uint8List cbz(Map<String, List<int>> pages, {bool serre = false}) {
  final corps = <int>[], fin = <int>[];
  for (final e in pages.entries) {
    final n = utf8.encode(e.key), d = serre ? ZLibEncoder(raw: true).convert(e.value) : e.value, debut = corps.length;
    final commun = [...le(20, 2), ...le(0x800, 2), ...le(serre ? 8 : 0, 2), ...le(0, 4), ...le(0, 4), ...le(d.length, 4), ...le(e.value.length, 4), ...le(n.length, 2), ...le(0, 2)];
    corps.addAll([...le(0x04034b50, 4), ...commun, ...n, ...d]);
    fin.addAll([...le(0x02014b50, 4), ...le(20, 2), ...commun, ...le(0, 10), ...le(debut, 4), ...n]);
  }
  return Uint8List.fromList([...corps, ...fin, ...le(0x06054b50, 4), ...le(0, 4), ...le(pages.length, 2), ...le(pages.length, 2), ...le(fin.length, 4), ...le(corps.length, 4), ...le(0, 2)]);
}

List<String> plan(List<Planche> l) => [for (final p in l) p.map((m) => '${m.page + 1}${switch (m.part) { Part.entiere => '', Part.gauche => 'g', Part.droite => 'd' }}').join('+')];
const debout = (800, 1200), large = (1600, 1200);

void main() {
  group('tailles', () {
    test('lues dans l’en-tête', () {
      expect(tailleImage(png(3000, 4500)), (3000, 4500));
      expect(tailleImage(jpg(720, 4000)), (720, 4000));
      expect(tailleImage(Uint8List.fromList([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBPVP8X'), ...le(10, 4), 0, 0, 0, 0, ...le(719, 3), ...le(3999, 3)])), (720, 4000));
      expect(tailleImage(Uint8List.fromList([...ascii.encode('GIF89a'), ...le(50, 2), ...le(60, 2)])), (50, 60));
      expect(tailleImage(Uint8List.fromList([1, 2, 3])), null);
    });
    for (final serre in [false, true]) {
      test('d’un CBZ ${serre ? 'compressé' : 'simple'}, même loin dans la page', () async {
        final d = Directory.systemTemp.createTempSync('yomi');
        final f = File('${d.path}/a.cbz')..writeAsBytesSync(cbz({'2.png': [...png(30, 40), ...List.filled(300000, 7)], '1.jpg': jpg(720, 4000, 60000), '3.jpg': [1, 2, 3]}, serre: serre));
        final r = await ouvrirCbz(f.path);
        expect(r.map((p) => (p.$2, p.$3)), [(720, 4000), (30, 40), (2, 3)], reason: 'une page illisible garde une place');
        d.deleteSync(recursive: true);
      });
    }
  });

  group('planches', () {
    test('une par une', () => expect(plan(planches([debout, large, debout])), ['1', '2', '3']));
    test('deux par deux, une double page reste seule', () {
      expect(plan(planches([debout, debout, debout, large, debout, debout], deux: true)), ['1+2', '3', '4', '5+6']);
      expect(plan(planches([debout, debout, debout], deux: true, decale: true)), ['1', '2+3']);
    });
    test('double page coupée : la moitié droite d’abord en manga', () {
      expect(plan(planches([large, debout], couper: true, versGauche: true)), ['1d', '1g', '2']);
      expect(plan(planches([large, debout], couper: true)), ['1g', '1d', '2']);
      expect(plan(planches([large], couper: true, versGauche: true, inverse: true)), ['1g', '1d']);
    });
  });

  test('format trouvé tout seul, sauf si la source le dit', () {
    expect(modeAuto([(720, 855), (720, 4000), (720, 4000)], 0), Mode.webtoon);
    expect(modeAuto([debout, debout, large], 0), Mode.manga);
    expect(modeAuto([debout], 2), Mode.comics);
    expect(modeAuto([debout], 4), Mode.webtoon);
    expect(modeAuto([], 0), Mode.manga);
  });

  test('filtres', () {
    List<int> passe(List<double> m, List<int> c) => [for (var i = 0; i < 3; i++) (m[i * 5] * c[0] + m[i * 5 + 1] * c[1] + m[i * 5 + 2] * c[2] + m[i * 5 + 4]).round()];
    expect(filtres(), null);
    expect(passe(filtres(inverse: true)!, [255, 0, 10]), [0, 255, 245]);
    expect(passe(filtres(sombre: .5)!, [200, 100, 0]), [100, 50, 0]);
    expect(passe(filtres(chaud: 1)!, [255, 255, 255]), [255, 184, 89]);
    final g = passe(filtres(gris: true)!, [255, 0, 0]);
    expect(g.toSet().length, 1);
  });

  test('bordures rognées, sauf sur une page presque vide', () {
    Uint8List page(int fond, int dessin, int x0, int y0, int x1, int y1) {
      final d = Uint8List(100 * 100 * 4);
      for (var y = 0; y < 100; y++) {
        for (var x = 0; x < 100; x++) {
          d.fillRange((y * 100 + x) * 4, (y * 100 + x) * 4 + 4, x >= x0 && x < x1 && y >= y0 && y < y1 ? dessin : fond);
        }
      }
      return d;
    }
    expect(cadreUtile(page(255, 0, 10, 20, 90, 95), 100, 100), (.09, .19, .91, .96));
    expect(cadreUtile(page(0, 255, 10, 20, 90, 95), 100, 100), (.09, .19, .91, .96));
    expect(cadreUtile(page(255, 0, 45, 45, 55, 55), 100, 100), (0, 0, 1, 1));
    expect(cadreUtile(page(255, 0, 0, 0, 0, 0), 100, 100), (0, 0, 1, 1));
  });

  test('zones à cliquer', () {
    expect(zone('disabled', .1, .5), 0);
    expect([for (final x in [.1, .5, .9]) zone('left-right', x, .5)], [-1, 0, 1]);
    expect([zone('l-shaped', .5, .1), zone('l-shaped', .1, .5), zone('l-shaped', .5, .5), zone('l-shaped', .1, .9)], [-1, -1, 0, 1]);
    expect([zone('kindle', .1, .1), zone('kindle', .1, .9), zone('kindle', .6, .9)], [0, -1, 1]);
    expect([zone('edge', .1, .5), zone('edge', .5, .9), zone('edge', .5, .1)], [1, -1, 0]);
  });

  group('pages en avance', () {
    late Map<int, Completer<String>> c;
    late List<String> jetees;
    late Tampon<int, String> t;
    setUp(() {
      c = {};
      jetees = [];
      t = Tampon((k, l) => (c[k] = Completer()).future, jetees.add);
    });
    Future<void> tour() => Future<void>.delayed(Duration.zero);
    test('deux à la fois, dans l’ordre demandé', () async {
      t.vouloir([(5, 100), (6, 100), (4, 100)]);
      expect(c.keys, [5, 6]);
      c[6]!.complete('six');
      await tour();
      expect(t[6], 'six');
      expect(c.keys, [5, 6, 4]);
    });
    test('une seule page est refaite, l’ancienne reste en attendant', () async {
      t.vouloir([(1, 100), (2, 100)]);
      c[1]!.complete('anglais');
      c[2]!.complete('deux');
      await tour();
      final deux = c[2];
      t.refaireUne(1);
      expect(t[1], 'anglais');
      c[1]!.complete('français');
      await tour();
      expect(t[1], 'français');
      expect(jetees, ['anglais']);
      expect(identical(c[2], deux), true);
    });
    test('une page changée pendant qu’elle se charge est relue', () async {
      t.vouloir([(1, 100)]);
      final avant = c[1]!;
      t.refaireUne(1);
      avant.complete('anglais');
      await tour();
      expect(identical(c[1], avant), false);
      final apres = c[1]!..complete('français');
      await tour();
      expect(t[1], 'français');
      expect(identical(c[1], apres), true);
    });
    test('ce qui s’éloigne est jeté, même arrivé trop tard', () async {
      t.vouloir([(1, 100), (2, 100)]);
      c[1]!.complete('un');
      await tour();
      t.vouloir([(3, 100)]);
      expect(jetees, ['un']);
      c[2]!.complete('deux');
      await tour();
      expect(jetees, ['un', 'deux']);
      expect(t[2], null);
    });
    test('agrandie : l’ancienne reste visible en attendant la nette', () async {
      t.vouloir([(1, 100)]);
      c[1]!.complete('petite');
      await tour();
      t.vouloir([(1, 300)]);
      expect(t[1], 'petite');
      c[1]!.complete('nette');
      await tour();
      expect(t[1], 'nette');
      expect(jetees, ['petite']);
    });
    test('une page en panne ne bloque pas les autres et se réessaie', () async {
      t.vouloir([(1, 100), (2, 100), (3, 100)]);
      c[1]!.completeError('abîmée');
      await tour();
      expect(t.erreur(1), 'abîmée');
      expect(c.keys, contains(3));
      c[2]!.complete('deux');
      await tour();
      t.reessayer(1);
      c[1]!.complete('un');
      await tour();
      expect(t[1], 'un');
    });
    test('fermé pendant un chargement', () async {
      t.vouloir([(1, 100)]);
      t.dispose();
      c[1]!.complete('un');
      await tour();
      expect(jetees, ['un']);
    });
  });

  group('séance', () {
    late Directory d;
    late Depot p;
    late Seance s;
    setUp(() async {
      d = Directory.systemTemp.createTempSync('yomi');
      for (var i = 1; i <= 3; i++) {
        File('${d.path}/cbz/Titre/Chapitre $i.cbz')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(cbz({for (var n = 1; n <= 4; n++) '$n.png': png(80, 120)}));
      }
      p = Depot(donnees: '${d.path}/pc', drive: null, cbzParDefaut: '${d.path}/cbz');
      await p.relire();
      s = Seance(p, p.serie('local', 'Titre')!);
    });
    tearDown(() async {
      await s.fermer();
      d.deleteSync(recursive: true);
    });
    Lecture? lu(int i) => p.serie('local', 'Titre')!.chapitres[i].lecture;

    test('ouvrir à la première page n’écrit rien', () async {
      s.vu(await s.ouvrir(0), 0, 0);
      await s.fermer();
      expect(lu(0), null);
    });
    test('l’avancée est gardée, et reprise au même endroit', () async {
      s.vu(await s.ouvrir(0), 2, 2);
      expect(s.depart(0), 2);
      await s.fermer();
      expect((lu(0)!.page, lu(0)!.total, lu(0)!.fini), (3, 4, false));
      final autre = Depot(donnees: '${d.path}/pc', drive: null, cbzParDefaut: '${d.path}/cbz');
      await autre.relire();
      expect(Seance(autre, autre.serie('local', 'Titre')!).depart(0), 2);
    });
    test('gardée pendant la lecture, sans attendre la fermeture', () async {
      s.vu(await s.ouvrir(0), 1, 1);
      await s.garder();
      expect(File('${d.path}/pc/app/mes-avance.json').readAsStringSync(), contains('Chapitre 1.cbz'));
    });
    test('fini à la dernière page, même en double page, et le reste ensuite', () async {
      final o = await s.ouvrir(0);
      s.vu(o, 2, 3);
      s.vu(o, 1, 1);
      await s.fermer();
      expect((lu(0)!.fini, lu(0)!.page), (true, 2));
      expect(s.depart(0), 0, reason: 'un chapitre fini se relit depuis le début');
    });
    test('chapitre suivant, en sautant les lus si demandé', () async {
      expect([s.voisin(0, 1), s.voisin(2, 1), s.voisin(0, -1)], [1, null, null]);
      s.vu(await s.ouvrir(1), 3, 3);
      expect(s.voisin(0, 1), 1);
      await p.regler('lecteur.sauter', true);
      expect(s.voisin(0, 1), 2);
    });
    test('un chapitre illisible se réessaie', () async {
      final f = File('${d.path}/cbz/Titre/Chapitre 2.cbz'), bon = f.readAsBytesSync();
      f.writeAsStringSync('rien');
      await expectLater(s.ouvrir(1), throwsFormatException);
      f.writeAsBytesSync(bon);
      expect((await s.ouvrir(1)).total, 4);
    });
  });
}
