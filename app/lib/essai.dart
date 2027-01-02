// ignore_for_file: use_build_context_synchronously
// Essai automatique : avec YOMIBULLE_ESSAI=<dossier>, l'app parcourt ses écrans, les photographie, mesure sa fluidité et se ferme.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'ecrans/bibliotheque.dart';
import 'ecrans/commun.dart';
import 'main.dart';

class Essai {
  Essai(this.a);
  static final dossier = Platform.environment['YOMIBULLE_ESSAI'];
  final AccueilState a;

  Future<void> attendre(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> photo(String nom) async {
    await attendre(900);
    RenderObject? r = a.context.findRenderObject();
    RenderRepaintBoundary? tout;
    for (; r != null; r = r.parent) {
      if (r is RenderRepaintBoundary) tout = r;
    }
    final i = await tout!.toImage();
    File('$dossier/$nom.png').writeAsBytesSync((await i.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
  }

  Future<void> lancer() async {
    final j = <String, Object>{'series': a.depot.series.length, 'historique': a.depot.historique.length, 'erreur': a.depot.erreur ?? ''};
    await attendre(3000);
    await photo('1-bibliotheque');
    final images = <FrameTiming>[];
    void noter(List<FrameTiming> l) => images.addAll(l);
    SchedulerBinding.instance.addTimingsCallback(noter);
    BibliothequeState? b;
    void chercher(Element e) => e is StatefulElement && e.state is BibliothequeState ? b ??= e.state as BibliothequeState : e.visitChildren(chercher);
    a.context.visitChildElements(chercher);
    if (b!.defile.hasClients && b!.defile.position.maxScrollExtent > 0) {
      await b!.defile.animateTo(b!.defile.position.maxScrollExtent, duration: const Duration(seconds: 4), curve: Curves.linear);
      await attendre(1000);
      final t = [for (var i = 1; i < images.length; i++) (images[i].timestampInMicroseconds(ui.FramePhase.rasterFinish) - images[i - 1].timestampInMicroseconds(ui.FramePhase.rasterFinish)) / 1000]..sort();
      if (t.length > 10) j['defilement'] = {'images': t.length, 'median ms': t[t.length ~/ 2], '99% ms': t[(t.length * .99).floor()], 'pire ms': t.last};
      b!.defile.jumpTo(0);
    }
    SchedulerBinding.instance.removeTimingsCallback(noter);
    for (final (nom, s) in [('2-fiche-cbz', a.depot.series.where((s) => s.locale && s.chapitres.any((c) => c.surPC)).firstOrNull), ('3-fiche-en-ligne', a.depot.series.where((s) => !s.locale).firstOrNull)]) {
      if (s == null) continue;
      a.ouvrir(s);
      await photo(nom);
      if (nom.startsWith('2')) {
        menuSerie(a.context, s, const Offset(300, 250));
        await photo('2b-menu');
        Navigator.of(a.context, rootNavigator: true).pop();
      }
      a.retour();
    }
    a.aller(Onglet.historique);
    await photo('4-historique');
    a.aller(Onglet.reglages);
    await photo('5-parametres');
    await a.depot.regler('couleur', 'bleu');
    await photo('5b-couleur');
    a.aller(Onglet.recherche);
    a.recherche.text = 'so';
    await photo('6-recherche');
    a.aller(Onglet.bibliotheque);
    await a.depot.regler('theme', a.context.mounted && CupertinoTheme.brightnessOf(a.context) == Brightness.dark ? 'clair' : 'sombre');
    await photo('7-autre-theme');
    if (Platform.environment['YOMIBULLE_ESSAI_AJOUT'] != null) {
      // la fenêtre de Windows est remplie par le script d'essai
      await a.ajouter();
      j['apres ajout'] = a.depot.series.length;
    }
    j['memoire Mo'] = ProcessInfo.currentRss >> 20;
    File('$dossier/mesure.json').writeAsStringSync(jsonEncode(j));
    exit(0);
  }
}
