import 'dart:io';
import 'dart:ui' as ui;
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/couvertures.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/coeur/traduction.dart';
import 'package:yomibulle/ecrans/commun.dart';
import 'package:yomibulle/ecrans/lecteur.dart';
import 'package:yomibulle/ecrans/lecteur_bande.dart';
import 'package:yomibulle/ecrans/lecteur_pages.dart';
import 'package:yomibulle/ecrans/raccourcis.dart';
import 'lecture_test.dart' show cbz;

Future<Uint8List> dessin(int l, int h) async {
  final r = ui.PictureRecorder();
  Canvas(r).drawRect(Rect.fromLTWH(0, 0, l.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF3366FF));
  final i = await r.endRecording().toImage(l, h);
  return (await i.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

/// Un moteur qui retient ce qu'on lui demande.
class FauxMoteur extends Traduction {
  FauxMoteur() : super(() => throw StateError('jamais lancé'));
  final demandes = <Map<String, Object?>?>[];
  final faux = <(String, int), PageTraduite>{};
  int reessais = 0;
  @override
  void lire(Map<String, Object?>? l) => demandes.add(l);
  @override
  PageTraduite? page(String c, int i) => faux[(c, i)];
  @override
  int faites(String c) => faux.length;
  @override
  Future<void> charger() async {}
  @override
  Future<void> reessayer() async => reessais++;
  void pose(String c, int i, PageTraduite p) {
    faux[(c, i)] = p;
    notifyListeners();
    change?.call(c, i);
  }
}

void main() {
  FauxMoteur? moteur;
  late Directory d;
  late Depot depot;
  setUp(() => d = Directory.systemTemp.createTempSync('yomi'));
  tearDown(() {
    moteur = null;
    try {
      d.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  /// Laisse passer le vrai temps : lecture des fichiers, décodage, animations.
  Future<void> attendre(WidgetTester t, [int tours = 12]) async {
    for (var i = 0; i < tours; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<LecteurState> ouvrir(WidgetTester t, {bool webtoon = false, int rang = 0, int n = 6, Map<String, Object> reglages = const {}}) async {
    t.view.physicalSize = const Size(1200, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      final p = await (webtoon ? dessin(80, 400) : dessin(80, 120));
      for (var i = 1; i <= 3; i++) {
        File('${d.path}/cbz/Titre/Chapitre $i.cbz')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(cbz({for (var x = 1; x <= n; x++) '$x.png': p}));
      }
      depot = Depot(donnees: '${d.path}/pc', drive: null, cbzParDefaut: '${d.path}/cbz');
      await depot.relire();
      for (final e in reglages.entries) {
        await depot.regler('lecteur.${e.key}', e.value);
      }
    });
    await t.pumpWidget(Chez(depot: depot, couvertures: Couvertures(depot.couvertures), traduction: moteur, child: const CupertinoApp(home: SizedBox(key: Key('accueil')))));
    final s = depot.serie('local', 'Titre')!;
    lire(t.element(find.byKey(const Key('accueil'))), s, s.chapitres[rang]);
    await attendre(t);
    return t.state<LecteurState>(find.byType(Lecteur));
  }

  Future<void> touche(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await attendre(t, 6);
  }

  Future<void> cran(WidgetTester t, double y, [Offset ou = const Offset(600, 450)]) async {
    final p = TestPointer(1, PointerDeviceKind.mouse)..hover(ou);
    await t.sendEventToBinding(p.scroll(Offset(0, y)));
    await attendre(t, 14);
  }

  Future<void> finir(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await attendre(t, 4);
  }

  testWidgets('manga : la flèche gauche avance, deux pages à la fois, et l’avancée est gardée', (t) async {
    final l = await ouvrir(t);
    expect(l.mode.code, 'rtl');
    await touche(t, LogicalKeyboardKey.arrowLeft);
    expect(l.seance.page, 2);
    await touche(t, LogicalKeyboardKey.arrowRight);
    expect(l.seance.page, 0);
    await touche(t, LogicalKeyboardKey.space);
    await touche(t, LogicalKeyboardKey.escape);
    await attendre(t, 20);
    expect(find.byType(Lecteur), findsNothing);
    expect(depot.serie('local', 'Titre')!.chapitres.first.lecture!.page, 3);
    await finir(t);
  });

  testWidgets('molette : un cran, une page ; avec Ctrl, agrandit ; double clic, revient', (t) async {
    final l = await ouvrir(t);
    await cran(t, 100);
    expect(l.seance.page, 2);
    expect(l.barres, false);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await cran(t, -300);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    final p = t.state<VuePagesState>(find.byType(VuePages));
    expect(p.z, greaterThan(1.5));
    await cran(t, 100);
    expect(l.seance.page, 2, reason: 'agrandie, la molette déplace la page');
    await t.tapAt(const Offset(600, 450));
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(const Offset(600, 450));
    await attendre(t);
    expect(p.z, 1);
    await finir(t);
  });

  testWidgets('après la dernière page : annonce, puis chapitre suivant, et retour à la fin du précédent', (t) async {
    final l = await ouvrir(t, n: 2);
    await touche(t, LogicalKeyboardKey.space);
    expect(find.text('Suivant : Chapitre 2'), findsOneWidget);
    await touche(t, LogicalKeyboardKey.space);
    await attendre(t);
    expect((l.seance.ouvert!.rang, l.seance.page), (1, 0));
    await touche(t, LogicalKeyboardKey.arrowRight);
    await touche(t, LogicalKeyboardKey.arrowRight);
    await attendre(t);
    expect(l.seance.ouvert!.rang, 0);
    expect(l.seance.depart(0), 0, reason: 'fini');
    await finir(t);
  });

  testWidgets('clic : montre et cache les barres ; une zone tourne la page', (t) async {
    final l = await ouvrir(t);
    await t.tapAt(const Offset(600, 450));
    await attendre(t);
    expect(l.barres, false);
    await t.runAsync(() => depot.regler('lecteur.zones', 'left-right'));
    await attendre(t, 3);
    await t.tapAt(const Offset(50, 450));
    await attendre(t);
    expect(l.seance.page, 2, reason: 'en manga, la gauche est la suite');
    await finir(t);
  });

  testWidgets('changer de disposition garde la page', (t) async {
    final l = await ouvrir(t);
    await touche(t, LogicalKeyboardKey.space);
    await t.runAsync(() => depot.regler('lecteur.disposition', 'une'));
    await attendre(t);
    expect(l.seance.page, 2);
    await touche(t, LogicalKeyboardKey.space);
    expect(l.seance.page, 3);
    await finir(t);
  });

  testWidgets('webtoon : le chapitre d’avant s’ajoute sans bouger l’écran, celui d’après suit', (t) async {
    final l = await ouvrir(t, webtoon: true, rang: 1);
    expect(l.mode.code, 'webtoon');
    final b = t.state<VueBandeState>(find.byType(VueBande));
    expect(b.chapitres.map((c) => c.rang), containsAllInOrder([0, 1]));
    expect((l.seance.ouvert!.rang, l.seance.page), (1, 0));
    final ou = b.defile.position.pixels;
    expect(ou, b.debuts[b.bouts.indexWhere((x) => x.c.rang == 1)]);
    await cran(t, 100);
    expect(b.defile.position.pixels, closeTo(ou + 160, 1));
    await touche(t, LogicalKeyboardKey.end);
    await touche(t, LogicalKeyboardKey.space);
    await touche(t, LogicalKeyboardKey.space);
    await attendre(t, 20);
    for (var i = 0; i < 12 && l.seance.ouvert!.rang != 2; i++) {
      await touche(t, LogicalKeyboardKey.space);
      await attendre(t, 10);
    }
    expect(l.seance.ouvert!.rang, 2);
    expect(l.seance.depart(1), 0, reason: 'le chapitre 2 est fini');
    await finir(t);
  });

  testWidgets('webtoon : élargir garde la même page', (t) async {
    final l = await ouvrir(t, webtoon: true);
    await touche(t, LogicalKeyboardKey.space);
    await touche(t, LogicalKeyboardKey.space);
    await touche(t, LogicalKeyboardKey.space);
    final b = t.state<VueBandeState>(find.byType(VueBande)), p = l.seance.page;
    double part() {
      final m = b.defile.position.pixels + 450, i = b.debuts.lastIndexWhere((x) => x <= m);
      return i + (m - b.debuts[i]) / (b.debuts[i + 1] - b.debuts[i]);
    }

    final avant = part();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await cran(t, -100);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(b.largeur, greaterThan(850));
    expect(part(), closeTo(avant, .01));
    expect(l.seance.page, p);
    await finir(t);
  });

  testWidgets('chapitre illisible : message, et retour possible', (t) async {
    final l = await ouvrir(t);
    await t.runAsync(() async => File('${d.path}/cbz/Titre/Chapitre 3.cbz').writeAsStringSync('rien'));
    l.ouvrir(2);
    await attendre(t);
    expect(find.textContaining('ne s’ouvre pas'), findsOneWidget);
    await touche(t, LogicalKeyboardKey.keyP);
    await attendre(t);
    expect(find.textContaining('ne s’ouvre pas'), findsNothing);
    expect(l.ouvert!.rang, 1);
    await finir(t);
  });

  testWidgets('la vitesse de la molette est celle des réglages', (t) async {
    await ouvrir(t, webtoon: true, reglages: {'largeur': 800.0});
    final b = t.state<VueBandeState>(find.byType(VueBande));
    Future<double> course(double v) async {
      await t.runAsync(() => depot.regler('molette', v));
      final ou = b.defile.position.pixels;
      await cran(t, 100);
      return b.defile.position.pixels - ou;
    }

    expect(await course(1), closeTo(160, 1));
    expect(await course(3), closeTo(480, 1));
    expect(await course(.5), closeTo(80, 1));
    await finir(t);
  });

  testWidgets('raccourcis : changer une touche depuis le lecteur, puis s’en servir', (t) async {
    final l = await ouvrir(t);
    montrerRaccourcis(l.context);
    await attendre(t);
    await t.tap(find.text('Chapitre suivant'));
    await attendre(t, 2);
    expect(find.text('Appuie sur une touche…'), findsOneWidget);
    await touche(t, LogicalKeyboardKey.keyB);
    expect(find.textContaining('servait à « Marque-page »'), findsOneWidget);
    expect(l.seance.ouvert!.rang, 0, reason: 'le lecteur, dessous, ne bouge pas');
    await touche(t, LogicalKeyboardKey.escape);
    await attendre(t);
    expect(find.byType(PageRaccourcis), findsNothing);
    expect(find.byType(Lecteur), findsOneWidget);
    await touche(t, LogicalKeyboardKey.keyB);
    await attendre(t);
    expect(l.seance.ouvert!.rang, 1);
    await finir(t);
  });

  testWidgets('sans moteur, rien de la traduction n’est montré', (t) async {
    await ouvrir(t);
    await touche(t, LogicalKeyboardKey.keyT);
    expect(find.bySemanticsLabel('Traduire en français'), findsNothing);
    expect(find.textContaining('Traduction'), findsNothing);
  });

  testWidgets('T allume la traduction, l’image française remplace l’autre, T la retire', (t) async {
    final m = moteur = FauxMoteur();
    final l = await ouvrir(t, reglages: {'disposition': 'une'});
    expect(m.demandes.whereType<Map<String, Object?>>(), isEmpty);
    await touche(t, LogicalKeyboardKey.keyT);
    final q = m.demandes.last!, chaps = q['chaps']! as List;
    expect((q['de'], q['a'], q['suivant'], q['avance']), (1, 1, true, 7));
    expect(chaps.length, 2);
    expect((chaps.first as Map)['pages'], hasLength(6));
    final id = l.seance.ouvert!.chapitre.id;
    expect(l.images[(0, 0)]!.image.width, 80);
    final f = File('${d.path}/fr.png');
    await t.runAsync(() async => f.writeAsBytesSync(await dessin(40, 60)));
    m.pose(id, 1, PageTraduite('ok', f.path, 1, null));
    await attendre(t);
    expect(l.images[(0, 0)]!.image.width, 40);
    expect(l.images[(0, 1)]!.image.width, 80);
    expect(find.text('Traduction : 1 sur 6'), findsOneWidget);
    await touche(t, LogicalKeyboardKey.space);
    expect(m.demandes.last!['de'], 2);
    await touche(t, LogicalKeyboardKey.keyT);
    await attendre(t);
    expect(m.demandes.last, null);
    expect(l.images[(0, 0)]!.image.width, 80);
  });

  testWidgets('deux pages affichées sont demandées ensemble', (t) async {
    final m = moteur = FauxMoteur();
    await ouvrir(t, reglages: {'disposition': 'deux'});
    await touche(t, LogicalKeyboardKey.keyT);
    await touche(t, LogicalKeyboardKey.space);
    final q = m.demandes.last!;
    expect((q['a']! as int) - (q['de']! as int), 1);
  });

  testWidgets('une page traduite effacée du disque laisse l’originale', (t) async {
    final m = moteur = FauxMoteur();
    final l = await ouvrir(t, reglages: {'disposition': 'une'});
    await touche(t, LogicalKeyboardKey.keyT);
    m.pose(l.seance.ouvert!.chapitre.id, 1, PageTraduite('ok', '${d.path}/absente.jpg', 1, null));
    await attendre(t);
    expect(l.images[(0, 0)]!.image.width, 80);
  });

  testWidgets('un souci est montré même sans les barres, avec Réessayer', (t) async {
    final m = moteur = FauxMoteur();
    final l = await ouvrir(t);
    await touche(t, LogicalKeyboardKey.keyT);
    l.bouge();
    await attendre(t, 4);
    expect(find.textContaining('Traduction :'), findsNothing);
    m.erreur = 'Ollama est fermé.';
    m.pose('x', 1, const PageTraduite('cours', null, 0, null));
    await attendre(t, 4);
    expect(find.text('Ollama est fermé.'), findsOneWidget);
    await t.tap(find.text('Réessayer'));
    expect(m.reessais, 1);
    await attendre(t, 4);
  });
}
