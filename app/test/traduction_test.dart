import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/traduction.dart';

/// Un faux moteur : répond aux demandes et garde ce qu'il a reçu.
class Faux {
  late HttpServer s;
  final recus = <(String, Object?)>[];
  var etat = <String, Object?>{'v': 1, 'moteur': true, 'pages': <String, Object?>{}};
  var change = Completer<void>();
  int lances = 0, fermes = 0, coupe = 0;
  final morts = <Completer<void>>[];

  Future<Lien> ouvrir() async {
    lances++;
    s = await HttpServer.bind('127.0.0.1', 0);
    s.listen((r) async {
      final c = r.uri.path.replaceFirst('/api/', ''), t = await utf8.decodeStream(r), o = t.isEmpty ? null : jsonDecode(t);
      if (c != 'lecture/etat') recus.add(('${r.method} $c', o));
      if (r.headers.value('X-Token') != 'jeton') r.response.statusCode = 403;
      if (coupe > 0 && c == 'lecture') {
        coupe--;
        (await r.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      Object? rep = true;
      if (c == 'lecture/etat') {
        if ('${etat['v']}' == r.uri.queryParameters['v']) await change.future.timeout(const Duration(seconds: 2), onTimeout: () {});
        rep = etat;
      } else if (c == 'lecture/appel' && (o as Map)['F'] == 'etat') {
        rep = {'choisi': 'g', 'traducteurs': [{'id': '', 'nom': 'Hors ligne', 'cle': true}, {'id': 'g', 'nom': 'Gemma', 'service': 'IA sur ce PC', 'cle': true}, {'id': 'd', 'nom': 'DeepL', 'payant': true, 'cle': false}]};
      } else if (c == 'lecture/place') {
        rep = {'octets': 5, 'pages': 2};
      }
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode(rep));
      await r.response.close();
    });
    final mort = Completer<void>();
    morts.add(mort);
    return Lien('http://127.0.0.1:${s.port}', 'jeton', () {
      fermes++;
      s.close(force: true);
    }, mort.future);
  }

  void pose(Map<String, Object?> pages, {Object? erreur}) {
    etat = {'v': (etat['v']! as int) + 1, 'moteur': true, 'pages': pages, 'erreur': ?erreur};
    final c = change;
    change = Completer();
    c.complete();
  }

  List<Object?> lectures() => [for (final r in recus) if (r.$1 == 'PUT lecture') r.$2];
}

Future<void> jusqua(bool Function() f) async {
  for (var i = 0; i < 200 && !f(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  expect(f(), true);
}

void main() {
  late Faux f;
  late Traduction t;
  setUp(() {
    f = Faux();
    t = Traduction(f.ouvrir, pause: const Duration(milliseconds: 20));
  });
  tearDown(() => t.dispose());

  test('le moteur n’est lancé que si on en a besoin', () async {
    await pumpEventQueue();
    expect(f.lances, 0);
    t.lire({'c': 'a'});
    await jusqua(() => f.lectures().isNotEmpty);
    expect(f.lances, 1);
    expect(f.lectures().last, {'c': 'a'});
  });

  test('les pages finies arrivent, et seules celles qui changent sont signalées', () async {
    final vues = <String>[];
    t.change = (c, i) => vues.add('$c$i');
    t.lire({'c': 'a'});
    f.pose({'a': {'1': {'st': 'ok', 'f': 'x.jpg', 'v': 1}, '2': {'st': 'cours'}}});
    await jusqua(() => t.page('a', 1)?.fichier == 'x.jpg');
    expect(vues, ['a1']);
    f.pose({'a': {'1': {'st': 'ok', 'f': 'x.jpg', 'v': 1}, '2': {'st': 'ok', 'f': 'y.jpg', 'v': 1}}});
    await jusqua(() => vues.length == 2);
    expect(vues, ['a1', 'a2']);
    expect(t.faites('a'), 2);
  });

  test('tourner vite les pages n’envoie que la dernière demande', () async {
    for (var i = 1; i <= 30; i++) {
      t.lire({'de': i});
    }
    await jusqua(() => f.lectures().isNotEmpty && (f.lectures().last! as Map)['de'] == 30);
    expect(f.lectures().length, lessThan(5));
  });

  test('une connexion coupée est refaite sans le dire', () async {
    f.coupe = 1;
    t.lire({'c': 'a'});
    await jusqua(() => f.lectures().length == 2);
    expect(f.lances, 1);
  });

  test('le moteur qui s’arrête est relancé et reprend la lecture', () async {
    t.lire({'c': 'a'});
    await jusqua(() => f.lectures().length == 1);
    await f.s.close(force: true);
    f.morts.single.complete();
    await jusqua(() => f.lances == 2 && f.lectures().length == 2);
    expect(f.lectures().last, {'c': 'a'});
  });

  test('un moteur absent donne une erreur claire', () async {
    final x = Traduction(() async => throw const ProcessException('moteur', []), pause: const Duration(milliseconds: 20));
    x.lire({'c': 'a'});
    await jusqua(() => x.erreur != null);
    expect(x.erreur, 'Le moteur de traduction ne démarre pas.');
    x.dispose();
  });

  test('l’erreur du traducteur est montrée puis retirée', () async {
    t.lire({'c': 'a'});
    f.pose({}, erreur: {'kind': 'local', 'msg': 'Ollama est fermé.'});
    await jusqua(() => t.erreur == 'Ollama est fermé.');
    f.pose({});
    await jusqua(() => t.erreur == null);
  });

  test('les traducteurs, et ceux qui sont payants', () async {
    await t.charger();
    expect(t.traducteurs.map((x) => x.nom), ['Hors ligne', 'Gemma', 'DeepL']);
    expect(t.choisi?.id, 'g');
    expect(t.choisi?.payant, false);
    expect(t.traducteurs.last.pret, false);
    await t.choisir('');
    expect(f.recus.map((r) => r.$1), containsAllInOrder(['POST lecture/appel', 'POST lecture/regler']));
  });

  test('fermer le lecteur arrête tout', () async {
    t.lire({'c': 'a'});
    await jusqua(() => f.lectures().length == 1);
    t.lire(null);
    await jusqua(() => f.lectures().length == 2);
    expect((f.lectures().last! as Map)['chaps'], isEmpty);
    expect(t.page('a', 1), null);
  });
}
