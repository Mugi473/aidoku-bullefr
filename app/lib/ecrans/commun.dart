// Morceaux partagés par les écrans : accès au dépôt, couverture, dates, menus d'une série et d'un chapitre.
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/couvertures.dart';
import '../coeur/depot.dart';
import '../coeur/synchro.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'serie_reglages.dart';

class Chez extends InheritedNotifier<Depot> {
  const Chez({super.key, required Depot depot, required this.couvertures, this.traduction, required super.child}) : super(notifier: depot);
  final Couvertures couvertures;
  /// Absent : le moteur n'est pas installé, rien de la traduction n'est montré.
  final Traduction? traduction;
  static Traduction? moteur(BuildContext c) => c.getInheritedWidgetOfExactType<Chez>()!.traduction;
  static Depot de(BuildContext c) => c.dependOnInheritedWidgetOfExactType<Chez>()!.notifier!;
  static Depot lire(BuildContext c) => c.getInheritedWidgetOfExactType<Chez>()!.notifier!;
  static Couvertures images(BuildContext c) => c.getInheritedWidgetOfExactType<Chez>()!.couvertures;
}

class Couverture extends StatelessWidget {
  const Couverture(this.serie, {super.key, this.largeur = 420, this.titre = true});
  final Serie serie;
  final int largeur;
  final bool titre;
  @override
  Widget build(BuildContext context) {
    final sans = ColoredBox(
      color: context.carte,
      child: titre ? Center(child: Padding(padding: const EdgeInsets.all(10), child: Icon(CupertinoIcons.book, size: 30, color: context.gris))) : null,
    );
    return FutureBuilder<String?>(
      future: Chez.images(context).de(serie),
      builder: (_, r) => r.data == null
          ? sans
          : Image(
              image: ResizeImage(FileImage(File(r.data!)), width: largeur),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => sans,
              frameBuilder: (_, e, i, tout) => tout ? e : AnimatedOpacity(opacity: i == null ? 0 : 1, duration: const Duration(milliseconds: 150), child: e),
            ),
    );
  }
}

int joursDepuis(DateTime d, [DateTime? maintenant]) {
  final n = maintenant ?? DateTime.now();
  return DateTime.utc(n.year, n.month, n.day).difference(DateTime.utc(d.year, d.month, d.day)).inDays;
}

String jour(DateTime d, [DateTime? maintenant]) {
  final n = joursDepuis(d, maintenant);
  if (n <= 0) return 'Aujourd’hui';
  if (n == 1) return 'Hier';
  if (n < 7) return 'Il y a $n jours';
  return '${'${d.day}'.padLeft(2, '0')}/${'${d.month}'.padLeft(2, '0')}/${d.year}';
}

String heure(DateTime d) => '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}';
String nChapitres(int n) => n <= 1 ? '$n chapitre' : '$n chapitres';

/// Chapitre à ouvrir : celui en cours, sinon le premier non lu après le dernier terminé.
Chapitre? prochain(Serie s) {
  final l = s.chapitres;
  if (!s.locale || l.isEmpty) return null;
  final lus = l.where((c) => c.lecture != null).toList()..sort((a, b) => b.lecture!.date.compareTo(a.lecture!.date));
  if (lus.isEmpty) return l.first;
  if (!lus.first.fini) return lus.first;
  return l.skip(l.indexOf(lus.first) + 1).where((c) => !c.fini).firstOrNull ?? l.where((c) => !c.fini).firstOrNull;
}

void menuSerie(BuildContext c, Serie s, [Offset? ou]) {
  final d = Chez.lire(c);
  menu(c, ou: ou, titre: s.titre, [
    if (s.gardee) choix('Modifier les catégories', () => categories(c, s), icone: CupertinoIcons.folder),
    if (s.locale && s.nonLus > 0) choix('Tout marquer comme lu', () => d.marquerLu(s, [for (final x in s.chapitres) if (!x.fini) x], true), icone: CupertinoIcons.checkmark_circle),
    if (s.locale && s.chapitres.any((x) => x.lecture != null)) choix('Tout marquer comme non lu', () => d.marquerLu(s, [for (final x in s.chapitres) if (x.lecture != null) x], false), icone: CupertinoIcons.circle),
    if (s.locale && Chez.moteur(c) != null) choix('Lexique, personnages et police', () => reglagesSerie(c, s.titre), icone: CupertinoIcons.person_2),
    if (s.gardee)
      choix('Retirer de la bibliothèque', () => retirer(c, s), icone: CupertinoIcons.trash, rouge: true)
    else
      choix('Ajouter à la bibliothèque', () => d.garder(s, true), icone: CupertinoIcons.bookmark),
  ]);
}

Future<void> retirer(BuildContext c, Serie s) async {
  final d = Chez.lire(c);
  final ou = d.synchro ? 'Elle sera aussi retirée de ton iPad et de ton iPhone.' : 'Elle sera retirée de ce PC.';
  if (await confirmer(c, 'Retirer « ${s.titre} » ?', s.locale ? '$ou Les fichiers CBZ restent où ils sont.' : ou, 'Retirer')) await d.garder(s, false);
}

Future<void> categories(BuildContext context, Serie s) {
  final d = Chez.lire(context), nouvelle = TextEditingController();
  final toutes = {for (final x in d.series) ...x.categories}, prises = {...s.categories};
  return showCupertinoDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (c) => StatefulBuilder(
      builder: (c, maj) {
        void ajouter() {
          final n = nouvelle.text.trim();
          if (n.isEmpty) return;
          maj(() {
            toutes.add(n);
            prises.add(n);
            nouvelle.clear();
          });
        }

        return CupertinoAlertDialog(
          title: const Text('Catégories'),
          content: Column(children: [
            const SizedBox(height: 8),
            for (final n in toutes.toList()..sort())
              Survol(
                action: () => maj(() => prises.contains(n) ? prises.remove(n) : prises.add(n)),
                child: SizedBox(
                  height: 38,
                  child: Row(children: [Expanded(child: Text(n, textAlign: TextAlign.left)), if (prises.contains(n)) Icon(CupertinoIcons.checkmark, size: 18, color: context.accent)]),
                ),
              ),
            const SizedBox(height: 6),
            CupertinoTextField(controller: nouvelle, placeholder: 'Nouvelle catégorie', onSubmitted: (_) => ajouter(), suffix: CupertinoButton(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: Size.zero, onPressed: ajouter, child: const Icon(CupertinoIcons.add, size: 18))),
          ]),
          actions: [
            CupertinoDialogAction(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () {
                ajouter();
                Navigator.pop(c);
                d.ranger(s, prises.toList());
              },
              child: const Text('OK'),
            ),
          ],
        );
      },
    ),
  );
}

String sousTitre(Chapitre c) => [
      if (c.date != null) jour(c.date!) else if (c.lecture != null) jour(deApple(c.lecture!.date)),
      if (c.lecture != null && !c.fini && c.lecture!.page > 0) 'Page ${c.lecture!.page}',
    ].join(' • ');

// Lignes de réglages.
Widget rang(String n, Widget w) => Container(
      constraints: const BoxConstraints(minHeight: 50),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Flexible(child: Text(n)), const SizedBox(width: 12), w]),
    );
Widget groupe(BuildContext context, String titre, List<Widget> l, [String? note]) => Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 7), child: Text(titre, style: TextStyle(fontSize: 13, color: context.gris))),
        Container(
          decoration: BoxDecoration(color: context.carte, borderRadius: BorderRadius.circular(12)),
          child: Column(children: [
            for (final (i, w) in l.indexed) ...[if (i > 0) Container(height: .7, margin: const EdgeInsets.only(left: 16), color: context.trait), w],
          ]),
        ),
        if (note != null) Padding(padding: const EdgeInsets.fromLTRB(16, 7, 16, 0), child: Text(note, style: TextStyle(fontSize: 12.5, color: context.gris))),
      ]),
    );
