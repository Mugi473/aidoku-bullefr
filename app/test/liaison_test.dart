import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/traduction.dart';
import 'package:yomibulle/ecrans/liaison.dart';

Map<String, Object?> etat({bool ecoute = true, int vu = 0, bool relie = true}) => {
      'ecoute': ecoute,
      'appareils': [if (relie) {'id': 'i1', 'nom': 'iPad', 'vu': vu}],
      'envois': [{'id': 'j', 'dev': 'i1', 'nom': 'iPad', 'serie': 'Solo', 'chap': '8', 'faites': 3, 'total': 9, 'fini': false, 'etape': ''}],
    };

void main() {
  final la = DateTime.now().millisecondsSinceEpoch;

  test('un appareil est présent s’il vient de demander quelque chose', () {
    expect(Liaison.lire(etat(vu: la)).active, true);
    expect(Liaison.lire(etat(vu: la - 60000)).active, false);
    expect(Liaison.lire(etat()).active, false);
    expect(Liaison.lire(etat()).recus.single.faites, 3);
  });

  test('la pastille dit ce qui se passe', () {
    expect(resume(null, lue: false).texte, 'Recherche…');
    expect(resume(null).texte, 'Le moteur ne répond pas');
    expect(resume(Liaison.lire(etat(relie: false))).texte, 'Aucun appareil relié');
    expect(resume(Liaison.lire(etat(ecoute: false, vu: la))).texte, 'Un autre Yomibulle est ouvert sur ce PC');
    expect(resume(Liaison.lire(etat())).texte, 'Aucun appareil à portée');
    expect(resume(Liaison.lire(etat(vu: la))).texte, 'Relié : iPad');
  });

  group('moteur', () {
    late HttpServer s;
    late List<Completer<void>> morts;
    late List<String> recus;
    late int lances;
    late Traduction t;
    setUp(() async {
      morts = [];
      recus = [];
      lances = 0;
      s = await HttpServer.bind('127.0.0.1', 0);
      s.listen((r) async {
        recus.add('${r.method} ${r.uri} ${await utf8.decodeStream(r)}');
        r.response.write(jsonEncode(switch (r.uri.path) {
          '/api/liaison' => etat(vu: la),
          '/api/link' => {'id': 'i2', 'code': 'yomibulle://x'},
          '/api/reserve' => [{'serie': 'Solo', 'pages': 2, 'octets': 10, 'chaps': [{'chap': '8', 'pages': 2, 'octets': 10}]}],
          _ => true,
        }));
        await r.response.close();
      });
      t = Traduction(() async {
        lances++;
        final m = Completer<void>();
        morts.add(m);
        return Lien('http://127.0.0.1:${s.port}', 'j', () {}, m.future);
      }, pause: const Duration(milliseconds: 5));
    });
    tearDown(() async {
      t.dispose();
      await s.close(force: true);
    });

    test('un appareil relié garde le moteur lancé, même s’il s’arrête', () async {
      t.garder();
      await pumpEventQueue();
      expect(lances, 1);
      morts.single.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(lances, 2);
    });

    test('un moteur remplacé qui finit plus tard n’arrête pas le nouveau', () async {
      t.garder();
      await pumpEventQueue();
      t.relancer();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(lances, 2);
      morts.first.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(lances, 2);
    });

    test('état, code, séries gardées et effacement', () async {
      expect((await t.liaison())!.active, true);
      expect((await t.nouveauCode())!.code, 'yomibulle://x');
      expect((await t.gardees()).single.chaps.single.chap, '8');
      await t.effacer('Solo', '8');
      await t.effacer('Solo');
      await t.limiter(1 << 30);
      expect(recus.sublist(3), ['POST /api/reserve/effacer {"Serie":"Solo","Chap":"8"}', 'POST /api/reserve/effacer {"Serie":"Solo"}', 'PUT /api/lecture/place?n=1073741824 ']);
    });
  });

  test('le code entier tient dans le QR code', () {
    final d = DessinCode('yomibulle://pc?h=192.168.1.10&p=8318&i=0123456789abcdef&k=${'A' * 43}');
    // les trois coins que l'appareil photo cherche
    final n = d.image.moduleCount;
    for (final (y, x) in [(0, 0), (0, n - 7), (n - 7, 0)]) {
      expect([for (var i = 0; i < 7; i++) d.image.isDark(y, x + i)], everyElement(true));
    }
    expect(d.shouldRepaint(DessinCode('autre')), true);
  });
}
