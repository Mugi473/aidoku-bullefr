import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomibulle/coeur/couvertures.dart';
import 'package:yomibulle/coeur/depot.dart';
import 'package:yomibulle/ecrans/commun.dart';
import 'package:yomibulle/ecrans/reglages.dart';

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('yomi'));
  tearDown(() {
    try {
      d.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  Future<ReglagesState> ouvrir(WidgetTester t, Size taille) async {
    t.view.physicalSize = taille;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final depot = Depot(donnees: '${d.path}/pc', drive: null, cbzParDefaut: '${d.path}/cbz');
    await t.pumpWidget(Chez(depot: depot, couvertures: Couvertures(depot.couvertures), child: CupertinoApp(home: Reglages(choisirDossier: () {}))));
    await t.pumpAndSettle();
    return t.state(find.byType(Reglages));
  }

  Future<void> cran(WidgetTester t, Offset ou, [double y = 120]) async {
    await t.sendEventToBinding((TestPointer(1, PointerDeviceKind.mouse)..hover(ou)).scroll(Offset(0, y)));
    await t.pumpAndSettle();
  }

  testWidgets('grande fenêtre : le menu reste à gauche, la rubrique s’ouvre à droite', (t) async {
    await ouvrir(t, const Size(1200, 900));
    expect(find.text('Thème'), findsOneWidget);
    expect(find.text('Dossier des CBZ'), findsNothing);
    await t.tap(find.text('Bibliothèque'));
    await t.pumpAndSettle();
    expect(find.text('Thème'), findsNothing);
    expect(t.getTopLeft(find.text('Dossier des CBZ')).dx, greaterThan(t.getTopRight(find.text('Lecteur')).dx));
  });

  testWidgets('chaque colonne défile sans l’autre', (t) async {
    final r = await ouvrir(t, const Size(1200, 400));
    await t.tap(find.text('Lecteur'));
    await t.pumpAndSettle();
    await cran(t, const Offset(900, 250));
    expect(r.defile.offset, greaterThan(0));
    expect(r.defileMenu.offset, 0);
    final avant = r.defile.offset;
    await cran(t, const Offset(100, 250));
    expect(r.defileMenu.offset, greaterThan(0));
    expect(r.defile.offset, avant);
  });

  testWidgets('une autre rubrique s’ouvre en haut', (t) async {
    final r = await ouvrir(t, const Size(1200, 400));
    r.choisir(Rubrique.lecteur);
    await t.pumpAndSettle();
    await cran(t, const Offset(900, 250));
    r.choisir(Rubrique.souris);
    await t.pumpAndSettle();
    expect(r.defile.offset, 0);
    expect(find.text('Raccourcis clavier'), findsOneWidget);
  });

  testWidgets('sans moteur, pas de rubrique Traduction', (t) async {
    await ouvrir(t, const Size(1200, 900));
    expect(find.text('Traduction en français'), findsNothing);
  });

  testWidgets('petite fenêtre : une colonne, avec un retour', (t) async {
    await ouvrir(t, const Size(600, 900));
    expect(find.text('Thème'), findsNothing);
    await t.tap(find.text('Apparence'));
    await t.pumpAndSettle();
    expect(find.text('Thème'), findsOneWidget);
    expect(find.text('Lecteur'), findsNothing);
    await t.tap(find.text('Paramètres'));
    await t.pumpAndSettle();
    expect(find.text('Lecteur'), findsOneWidget);
  });
}
