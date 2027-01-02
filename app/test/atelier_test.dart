import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/couvertures.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/coeur/traduction.dart';
import 'package:yomibulle/ecrans/cles.dart';
import 'package:yomibulle/ecrans/commun.dart';
import 'package:yomibulle/ecrans/convertir.dart';
import 'package:yomibulle/ecrans/panneau.dart';
import 'package:yomibulle/ecrans/serie_reglages.dart';

/// Un moteur qui répond tout de suite, sans programme lancé.
class FauxMoteur extends Traduction {
  FauxMoteur(this.repond) : super(() => throw const ProcessException('aucun', []));
  final Object? Function(String f, Map<Object?, Object?> o) repond;
  final recus = <(String, Object?)>[];
  Object? _rep(String f, Object? o) {
    recus.add((f, o));
    final r = repond(f, o is Map ? o : const {});
    if (r is Refus) throw r;
    return r;
  }

  @override
  Future<Object?> fonction(String f, [Object? o]) async => _rep(f, o);
  @override
  Future<Object?> demander(String methode, String chemin, [Object? corps]) async => _rep('$methode $chemin', corps);
  Iterable<Object?> de(String q) => [for (final r in recus) if (r.$2 case {'q': final x} when x == q) r.$2];
}

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('yomi'));
  tearDown(() {
    try {
      d.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  Future<void> montrer(WidgetTester t, FauxMoteur m, Widget w) async {
    t.view.physicalSize = const Size(1200, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final depot = Depot(donnees: '${d.path}/pc', drive: null, cbzParDefaut: '${d.path}/cbz');
    await t.pumpWidget(Chez(depot: depot, traduction: m, couvertures: Couvertures(depot.couvertures), child: CupertinoApp(home: Builder(builder: (c) => Center(child: CupertinoButton(onPressed: () => panneau(c, 'Essai', w), child: const Text('ouvrir')))))));
    await t.tap(find.text('ouvrir'));
    await t.pumpAndSettle();
  }

  Future<void> fermer(WidgetTester t) async {
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
  }

  final lexique = {'termes': [{'en': 'Hunter', 'fr': 'Chasseur'}], 'persos': [{'n': 'Jin', 'g': 'h', 'd': ''}, {'n': 'Ana', 'g': 'f', 'd': ''}], 'relations': [{'a': 'Jin', 'b': 'Ana', 't': 'tu'}]};

  testWidgets('lexique : un terme ajouté part à la fermeture, sans les lignes vides', (t) async {
    final m = FauxMoteur((f, o) => o['q'] == 'serie' ? lexique : {});
    await montrer(t, m, const Lexique('Solo'));
    await t.tap(find.text('Ajouter un terme'));
    await t.tap(find.text('Ajouter un terme'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(CupertinoTextField).at(2), ' Gate ');
    await t.enterText(find.byType(CupertinoTextField).at(3), 'Portail');
    expect(m.de('termes'), isEmpty);
    await fermer(t);
    expect(m.de('termes').single, {'q': 'termes', 'serie': 'Solo', 'v': [{'en': 'Hunter', 'fr': 'Chasseur'}, {'en': 'Gate', 'fr': 'Portail'}]});
    expect(m.recus.last.$1, 'POST lecture/regler');
  });

  testWidgets('lexique : rien de changé, rien d’envoyé, donc aucune page refaite', (t) async {
    final m = FauxMoteur((f, o) => o['q'] == 'serie' ? lexique : {});
    await montrer(t, m, const Lexique('Solo'));
    await fermer(t);
    expect(m.recus.length, 1);
  });

  testWidgets('personnages : une relation avec quelqu’un de retiré ne part pas', (t) async {
    final m = FauxMoteur((f, o) => o['q'] == 'serie' ? lexique : {});
    await montrer(t, m, const Personnages('Solo'));
    await t.tap(find.bySemanticsLabel('Retirer Ana'));
    await t.pumpAndSettle();
    await fermer(t);
    expect(m.de('persos').single, {'q': 'persos', 'serie': 'Solo', 'v': [{'n': 'Jin', 'g': 'h', 'd': ''}], 'relations': <Object>[]});
  });

  testWidgets('une lecture ratée ne vide pas le lexique', (t) async {
    final m = FauxMoteur((f, o) => const Refus('Le moteur ne répond pas.'));
    await montrer(t, m, const Lexique('Solo'));
    expect(find.text('Le moteur ne répond pas.'), findsOneWidget);
    await fermer(t);
    expect(m.de('termes'), isEmpty);
  });

  testWidgets('clé refusée : le service le dit, et elle peut être corrigée', (t) async {
    var bonne = false;
    final m = FauxMoteur((f, o) => switch (o['q']) { 'cle' => bonne ? {} : const Refus('Clé refusée par DeepL.'), 'quota' => {'utilises': 1200, 'limite': 500000}, _ => {} });
    await montrer(t, m, const CleService(Service(id: 'deepl', nom: 'DeepL', site: 'deepl.com', info: 'Gratuit', cle: false, modeles: [])));
    await t.enterText(find.byType(CupertinoTextField), ' abc ');
    await t.pump();
    await t.tap(find.text('Enregistrer'));
    await t.pumpAndSettle();
    expect(find.text('Clé refusée par DeepL.'), findsOneWidget);
    bonne = true;
    await t.tap(find.text('Enregistrer'));
    await t.pumpAndSettle();
    expect(find.text('Clé vérifiée et enregistrée.'), findsOneWidget);
    expect(find.text('1 200 sur 500 000'), findsOneWidget);
    expect(t.widget<CupertinoTextField>(find.byType(CupertinoTextField)).controller!.text, '');
    expect(t.widget<CupertinoTextField>(find.byType(CupertinoTextField)).obscureText, true);
  });

  testWidgets('plafond : zéro est refusé, une virgule est acceptée', (t) async {
    final m = FauxMoteur((f, o) => o['q'] == 'cles' ? {'style': 'libre', 'plafond': 5, 'memoire': 0, 'services': <Object>[]} : {});
    await montrer(t, m, const ClesStyle());
    await t.enterText(find.byType(CupertinoTextField), '0');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.text('Indique un plafond supérieur à 0.'), findsOneWidget);
    await t.enterText(find.byType(CupertinoTextField), '2,5');
    await fermer(t);
    expect(m.de('plafond').single, {'q': 'plafond', 'v': 2.5});
  });

  group('convertir', () {
    Map<String, Object?> etat({bool travail = false, String question = '', String ton = '', String fini = ''}) => {
          'lecture': false, 'travail': travail, 'avance': .5, 'texte': 'page 3 sur 6', 'message': '', 'fini': fini, 'question': question, 'options': {'crop': true, 'blank': false, 'dup': false}, 'prets': ton == 'ok' ? 0 : 1, 'sansNom': 0, 'doubles': 0,
          'fichiers': [{'id': 2, 'nom': 'Ma BD.pdf', 'serie': 'Ma BD', 'titre': 'Tome 01', 'pages': 6, 'web': false, 'verrou': false, 'mauvais': false, 'entieres': <Object>[], 'etat': ton == 'ok' ? 'Converti : 6 pages' : '6 pages', 'ton': ton}],
        };

    testWidgets('un CBZ déjà là n’est remplacé qu’après un oui', (t) async {
      var e = etat();
      final m = FauxMoteur((f, o) {
        if (o['q'] == 'lancer') e = o['remplacer'] == true ? etat(ton: 'ok', fini: 'x') : etat(question: '« Ma BD » existe déjà. Remplacer ?');
        return f == 'convertir' ? e : true;
      });
      await montrer(t, m, const Convertir());
      await t.tap(find.text('Convertir'));
      await t.pumpAndSettle();
      expect(m.de('lancer').length, 1);
      expect(m.recus.any((r) => r.$1 == 'PUT cbz/dossier' && r.$2 == '${d.path}/cbz'), true);
      await t.tap(find.text('Remplacer'));
      await t.pumpAndSettle();
      expect((m.de('lancer').last! as Map)['remplacer'], true);
      expect(find.text('Converti : 6 pages'), findsOneWidget);
    });

    test('un dossier garde le nom de ses sous-dossiers', () {
      Directory('${d.path}/BD/Tome 3').createSync(recursive: true);
      for (final n in ['BD/Tome 3/1.jpg', 'BD/Tome 3/notes.txt', 'BD/Tome 4.pdf']) {
        File('${d.path}/$n').writeAsStringSync('x');
      }
      expect({for (final f in fichiersDuDossier('${d.path}/BD')) f['rel']}, {'BD/Tome 3/1.jpg', 'BD/Tome 4.pdf'});
    });
  });

  test('téléchargement d’un modèle : toutes ses parties comptent', () {
    final a = Telechargement();
    a.lire({'status': 'pulling a', 'digest': 'a', 'total': 100, 'completed': 50});
    a.lire({'status': 'pulling b', 'digest': 'b', 'total': 300});
    expect(a.avance, .125);
    expect(a.fini, false);
    a.lire({'status': 'success'});
    expect(a.fini, true);
    a.lire({'error': 'plus de place'});
    expect(a.erreur, 'plus de place');
  });
}
