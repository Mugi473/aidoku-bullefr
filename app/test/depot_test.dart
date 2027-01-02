import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/coeur/synchro.dart';

void main() {
  late Directory d;
  late Depot p;
  File f(String n) => File('${d.path}/$n')..parent.createSync(recursive: true);
  void ecrire(String n, Object j) => f(n).writeAsStringSync(jsonEncode(j));
  Map lire(String n) => jsonDecode(f(n).readAsStringSync()) as Map;
  List<String> miens(String dossier, String genre) => Directory('${d.path}/$dossier').listSync().map((x) => x.uri.pathSegments.last).where((n) => n.startsWith('$genre-${p.appareil}')).toList();
  Entree e(String s, String m, {double date = 100}) => Entree(source: s, serie: m, titre: 'T $m', date: date);

  setUp(() {
    d = Directory.systemTemp.createTempSync('yomi');
    ecrire('drive/Mangas/Yomibulle/bibliotheque-AAAA.json', {'entries': [e('local', 'Nuage').versJson(), e('src', 'Ligne').versJson()]});
    ecrire('pc/relais/synchro/avance-AAAA.json', {
      'device': 'AAAA', 'name': 'iPad',
      'records': [const Lecture(source: 'local', serie: 'Nuage', chapitre: 'Tome 01.cbz', page: 7, total: 20, date: 50).versJson()],
    });
    ecrire('drive/Mangas/Yomibulle/avance-AAAA.json', {'device': 'AAAA', 'records': []});
    for (final n in ['drive/Mangas/Nuage/Tome 10.cbz', 'drive/Mangas/Nuage/Tome 01.cbz', 'cbz/Ici/Chapitre 1.cbz']) {
      f(n).writeAsStringSync('x');
    }
    p = Depot(donnees: '${d.path}/pc', drive: '${d.path}/drive', cbzParDefaut: '${d.path}/cbz');
  });
  tearDown(() => d.deleteSync(recursive: true));

  test('réunit iCloud, le relais et les CBZ du PC', () async {
    await p.relire();
    expect(p.series.map((s) => s.titre).toSet(), {'T Nuage', 'T Ligne', 'Ici'});
    final n = p.serie('local', 'Nuage')!;
    expect(n.chapitres.map((c) => c.titre), ['Volume 1', 'Volume 10']);
    expect(n.chapitres.first.lecture!.page, 7);
    expect(p.appareils.single.nom, 'iPad');
  });
  test('ouvrir l’app n’écrit rien chez les autres', () async {
    await p.relire();
    expect(miens('drive/Mangas/Yomibulle', ''), isEmpty);
    expect(Directory('${d.path}/pc/relais/synchro').listSync().length, 1);
  });
  test('retirer une série : écrit des deux côtés, et elle revient si un appareil la remet ensuite', () async {
    await p.relire();
    await p.garder(p.serie('src', 'Ligne')!, false);
    expect(p.series.any((s) => s.id == 'Ligne'), false);
    for (final x in ['drive/Mangas/Yomibulle', 'pc/relais/synchro']) {
      final j = lire('$x/bibliotheque-${p.appareil}.json')['entries'] as List;
      expect(j.single['isRemoved'], true);
    }
    ecrire('pc/relais/synchro/bibliotheque-BBBB.json', {'entries': [e('src', 'Ligne', date: versApple(DateTime.now()) + 60).versJson()]});
    await p.relire();
    expect(p.series.any((s) => s.id == 'Ligne'), true);
  });
  test('une série qui n’est que sur le PC n’est pas annoncée aux autres', () async {
    await p.relire();
    await p.garder(p.serie('local', 'Ici')!, false);
    expect(p.series.any((s) => s.id == 'Ici'), false);
    expect(p.toutes.any((s) => s.id == 'Ici'), true);
    expect(miens('drive/Mangas/Yomibulle', 'bibliotheque'), isEmpty);
  });
  test('marquer lu, puis non lu, puis un marque-page', () async {
    await p.relire();
    var s = p.serie('local', 'Nuage')!;
    await p.marquerLu(s, [s.chapitres[1]], true);
    s = p.serie('local', 'Nuage')!;
    expect(s.chapitres[1].fini, true);
    expect(s.nonLus, 1);
    await p.marquerLu(s, [s.chapitres[0]], false);
    s = p.serie('local', 'Nuage')!;
    expect(s.chapitres[0].lecture, null);
    final j = (lire('drive/Mangas/Yomibulle/avance-${p.appareil}.json')['records'] as List).cast<Map>();
    expect(j.firstWhere((r) => r['chapter'] == 'Tome 01.cbz')['removed'], true);
    expect(j.firstWhere((r) => r['chapter'] == 'Tome 10.cbz')['completed'], true);
    await p.marquer(s, s.chapitres[0]);
    expect(p.serie('local', 'Nuage')!.chapitres[0].marque, true);
  });
  test('synchronisation éteinte : les choix restent sur le PC', () async {
    await p.relire();
    await p.regler('synchro', false);
    await p.garder(p.serie('src', 'Ligne')!, false);
    expect(p.series.any((s) => s.id == 'Ligne'), false);
    expect(miens('pc/relais/synchro', 'bibliotheque'), isEmpty);
  });
  test('les choix et l’identifiant survivent à un redémarrage', () async {
    await p.relire();
    await p.garder(p.serie('src', 'Ligne')!, false);
    final q = Depot(donnees: '${d.path}/pc', drive: '${d.path}/drive', cbzParDefaut: '${d.path}/cbz');
    await q.relire();
    expect(q.appareil, p.appareil);
    expect(q.series.any((s) => s.id == 'Ligne'), false);
  });
  test('ajouter des CBZ : copiés, rangés par série, jamais écrasés', () async {
    await p.relire();
    f('dl/Solo 008 (2020).cbz').writeAsStringSync('abc');
    final r = await p.ajouter(['${d.path}/dl/Solo 008 (2020).cbz', '${d.path}/dl/absent.cbz']);
    expect((r.ajoutes, r.rates), (1, 1));
    expect(p.serie('local', 'Solo')!.chapitres.single.titre, 'Chapitre 8');
    expect(f('dl/Solo 008 (2020).cbz').existsSync(), true);
    f('dl/Solo 008 (2020).cbz').writeAsStringSync('autre');
    expect((await p.ajouter(['${d.path}/dl/Solo 008 (2020).cbz'])).ajoutes, 0);
    expect(File(p.serie('local', 'Solo')!.chapitres.single.chemin!).readAsStringSync(), 'abc');
  });
  test('historique : du plus récent au plus ancien, sans les chapitres juste marqués lus', () async {
    await p.relire();
    final s = p.serie('local', 'Nuage')!;
    await p.marquerLu(s, [s.chapitres[1]], true);
    expect(p.historique.map((h) => h.lecture.chapitre), ['Tome 01.cbz']);
    await p.effacerHistorique(p.historique.first, toute: true);
    expect(p.historique, isEmpty);
    expect(p.serie('local', 'Nuage')!.nonLus, 2);
  });
  test('tout effacer part aussi chez les autres', () async {
    await p.relire();
    await p.toutEffacer();
    expect(p.historique, isEmpty);
    final j = (lire('pc/relais/synchro/avance-${p.appareil}.json')['records'] as List).single as Map;
    expect([j['source'], j['manga'], j['chapter'], j['removed']], ['*', '*', '*', true]);
  });
  test('un fichier arrivé d’un autre appareil est vu', () async {
    await p.relire();
    expect(await p.aBouge(), false);
    expect(await p.aBouge(), false);
    ecrire('pc/relais/synchro/marques-BBBB.json', {'entries': []});
    expect(await p.aBouge(), true);
    expect(await p.aBouge(), false);
  });
}
