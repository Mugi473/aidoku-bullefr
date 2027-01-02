import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/cbz.dart';

/// Petit zip fait main : un fichier compressé, un autre tel quel.
Uint8List zip(Map<String, List<int>> f) {
  final b = BytesBuilder(), c = BytesBuilder();
  var n = 0;
  List<int> u16(int v) => [v & 255, v >> 8 & 255];
  List<int> u32(int v) => [...u16(v & 0xffff), ...u16(v >> 16)];
  f.forEach((nom, d) {
    final t = n.isEven, z = t ? ZLibEncoder(raw: true).convert(d) : d, o = b.length, k = utf8.encode(nom);
    final tete = [...u16(20), ...u16(0x800), ...u16(t ? 8 : 0), ...u32(0), ...u32(0), ...u32(z.length), ...u32(d.length), ...u16(k.length)];
    b.add([...u32(0x04034b50), ...tete, ...u16(3), ...k, 1, 2, 3, ...z]);
    c.add([...u32(0x02014b50), ...u16(20), ...tete, ...u16(0), ...u16(0), ...u16(0), ...u16(0), ...u32(0), ...u32(o), ...k]);
    n++;
  });
  final d = b.length;
  b.add(c.toBytes());
  b.add([...u32(0x06054b50), ...u32(0), ...u16(n), ...u16(n), ...u32(c.length), ...u32(d), ...u16(0)]);
  return b.toBytes();
}

void main() {
  test('pages d’un CBZ dans l’ordre, sans les fichiers parasites', () async {
    final d = Directory.systemTemp.createTempSync('yomi');
    addTearDown(() => d.deleteSync(recursive: true));
    final f = File('${d.path}/a.cbz')
      ..writeAsBytesSync(zip({'page 10.jpg': [10], 'page 2.jpg': [2, 2, 2], '__MACOSX/page 1.jpg': [0], 'ComicInfo.xml': [0], 'é/page 1.PNG': [1]}));
    final p = lireCbz(f.path);
    expect(p.map((x) => x.nom), ['page 2.jpg', 'page 10.jpg', 'é/page 1.PNG']);
    expect(lirePage(f.path, p[0]), [2, 2, 2]);
    expect(lirePage(f.path, p[1]), [10]);
  });
  test('un CBZ coupé ou faux donne une erreur claire', () {
    final d = Directory.systemTemp.createTempSync('yomi');
    addTearDown(() => d.deleteSync(recursive: true));
    final f = File('${d.path}/a.cbz')..writeAsBytesSync([1, 2, 3]);
    expect(() => lireCbz(f.path), throwsA(isA<FormatException>()));
  });
  test('titre d’un chapitre, comme sur l’iPad', () {
    expect(titreChapitre('Tome 01.cbz'), 'Volume 1');
    expect(titreChapitre('Solo Leveling 008.cbz'), 'Chapitre 8');
    expect(titreChapitre('Attack on Titan v01 (2012) (Digital) (danke-Empire).cbz'), 'Volume 1');
    expect(titreChapitre('One Piece Vol. 3 Ch. 21.5.cbz'), 'Vol. 3 Ch.21.5');
    expect(titreChapitre('Hors-série.cbz'), 'Hors-série');
  });
  test('série devinée pour un CBZ ajouté', () {
    expect(serieDe(r'C:\x\Attack on Titan v01 (2012) (Digital).cbz'), 'Attack on Titan');
    expect(serieDe(r'C:\x\Solo Leveling\000.cbz'), 'Solo Leveling');
    expect(serieDe(r'C:\x\Solo Leveling\Chapter 8.cbz'), 'Solo Leveling');
    expect(serieDe(r'C:\x\86 - 003.cbz'), '86');
  });
  test('ordre naturel', () {
    expect((['Ch 10', 'ch 9', 'Ch 1']..sort(ordreNaturel)), ['Ch 1', 'ch 9', 'Ch 10']);
  });
  test('nom d’un chapitre en ligne, seulement quand l’adresse le dit', () {
    expect(titreEnLigne('chapitre-12'), 'Chapitre 12');
    expect(titreEnLigne('/manga/x/chapter-4.5/'), 'Chapitre 4.5');
    expect(titreEnLigne('1031559'), null);
    expect(titreEnLigne('https://x.fr/manga/truc/9', serie: 'https://x.fr/manga/truc'), 'Chapitre 9');
    expect(titreEnLigne('47', source: 'multi.webtoon'), 'Chapitre 47');
    expect(titreEnLigne('/manga/86/', serie: '/manga/86/'), null);
  });
}
