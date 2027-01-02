// Fiche d'une série : couverture, boutons et chapitres.
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/depot.dart';
import 'allure.dart';
import 'commun.dart';
import 'lecteur.dart';
import 'liaison.dart';
import 'traducteur.dart';

class Fiche extends StatefulWidget {
  const Fiche(this.source, this.id, {super.key, this.liaison});
  final String source, id;
  /// Ouvre les réglages de la liaison.
  final VoidCallback? liaison;
  @override
  State<Fiche> createState() => _Fiche();
}

class _Fiche extends State<Fiche> {
  final defile = ScrollController();
  @override
  void initState() {
    super.initState();
    // le moteur et le traducteur mettent quelques secondes à démarrer : autant que ce soit avant d'ouvrir un chapitre
    final d = Chez.lire(context), s = d.serie(widget.source, widget.id), m = Chez.moteur(context);
    if (s != null && m != null && s.locale && traduite(d, s)) {
      if (m.traducteurs.isEmpty) m.charger();
      m.chauffer();
    }
  }

  @override
  void dispose() {
    defile.dispose();
    super.dispose();
  }

  Widget petit(IconData i, String nom, bool plein, VoidCallback a, {void Function(BuildContext)? long}) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Semantics(
          label: nom,
          button: true,
          child: Builder(
            builder: (c) => GestureDetector(
              onSecondaryTap: long == null ? null : () => long(c),
              child: CupertinoButton(
                padding: EdgeInsets.zero,
                minimumSize: const Size(40, 32),
                borderRadius: BorderRadius.circular(6),
                color: plein ? context.accent : context.rempli,
                onPressed: a,
                onLongPress: long == null ? null : () => long(c),
                child: Icon(i, size: 17, color: plein ? CupertinoColors.white : context.accent),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), s = d.serie(widget.source, widget.id);
    if (s == null) return const Vide(CupertinoIcons.book, 'Série introuvable', 'Elle n’est plus sur ce PC.');
    final recents = d.reglage('recents', true), l = recents ? s.chapitres.reversed.toList() : s.chapitres, p = prochain(s);
    return Molette(
      controller: defile,
      child: CustomScrollView(controller: defile, physics: const SansAttente(), slivers: [
        SliverToBoxAdapter(
          child: Stack(children: [
            Positioned(
              left: 0, right: 0, top: 0, height: 300,
              child: RepaintBoundary(
                child: ClipRect(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14, tileMode: TileMode.clamp), child: Couverture(s, titre: false))),
              ),
            ),
            Positioned(
              left: 0, right: 0, top: 0, height: 302,
              child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [context.fond.withValues(alpha: .35), context.fond]))),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 110, 20, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 114, height: 171, child: Couverture(s))),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(s.titre, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 6, children: [for (final n in [s.locale ? 'Fichiers locaux' : s.source.split('.').last, ...s.categories]) etiquette(n)]),
                      const SizedBox(height: 9),
                      Row(children: [
                        petit(s.gardee ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark, 'Bibliothèque', s.gardee, () => s.gardee ? retirer(context, s) : d.garder(s, true)),
                        if (s.locale && Chez.moteur(context) != null && d.reglage('traduction.bouton', true))
                          petit(traduite(d, s) ? CupertinoIcons.captions_bubble_fill : CupertinoIcons.captions_bubble, traduite(d, s) ? 'Ne plus traduire cette série' : 'Traduire cette série', traduite(d, s), () => traduire(context, s), long: (c) => menuTraducteur(c, Chez.moteur(context)!, serie: s.titre)),
                        if (Chez.moteur(context) != null && d.reglage('liaison.bouton', true)) BoutonLiaison(widget.liaison ?? () {}),
                      ]),
                    ]),
                  ),
                ]),
                const SizedBox(height: 16),
                if (s.locale)
                  CupertinoButton(
                    color: context.accent,
                    disabledColor: context.rempli,
                    borderRadius: BorderRadius.circular(25),
                    onPressed: p == null ? null : () => lire(context, s, p),
                    child: Text(
                      p == null ? (s.chapitres.isEmpty ? 'Aucun chapitre disponible' : 'Tous les chapitres lus') : '${s.chapitres.any((c) => c.lecture != null) ? 'Continuer la lecture' : 'Commencer à lire'} ${court(p.titre)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p == null ? context.gris : CupertinoColors.white, fontWeight: FontWeight.w500),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: context.carte, borderRadius: BorderRadius.circular(12)),
                    child: Text('Cette série vient d’une source en ligne. Le PC montre ce que tu en as lu ; il saura l’ouvrir dans une prochaine version.', style: TextStyle(fontSize: 14, color: context.gris)),
                  ),
                const SizedBox(height: 18),
                Row(children: [
                  Expanded(child: Text(s.locale ? nChapitres(l.length) : '${nChapitres(l.length)} ${l.length > 1 ? 'connus' : 'connu'}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                  Rond(recents ? CupertinoIcons.sort_down : CupertinoIcons.sort_up, recents ? 'Les derniers d’abord' : 'Les premiers d’abord', (_) => d.regler('recents', !recents), couleur: context.accent),
                ]),
              ]),
            ),
          ]),
        ),
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 90),
          sliver: SliverList.builder(itemCount: l.length, itemBuilder: (_, i) => ligne(d, s, l, i)),
        ),
      ]),
    );
  }

  String court(String t) => t.replaceFirst('Volume ', 'Vol. ').replaceFirst('Chapitre ', 'Ch.');

  Widget etiquette(String n) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: context.sombre ? const Color(0x4D5E8BFF) : const Color(0x335E8BFF), borderRadius: BorderRadius.circular(6)),
        child: Text(n, style: const TextStyle(fontSize: 12)),
      );

  Widget ligne(Depot d, Serie s, List<Chapitre> l, int i) {
    final c = l[i], sous = sousTitre(c);
    return Survol(
      action: s.locale ? () => lire(context, s, c) : null,
      menu: (x, ou) {
        final avant = s.chapitres.take(s.chapitres.indexOf(c) + 1).where((y) => !y.fini).toList();
        menu(x, ou: ou, titre: c.titre, [
          if (!c.fini) choix('Marquer comme lu', () => d.marquerLu(s, [c], true), icone: CupertinoIcons.checkmark_circle),
          if (c.lecture != null) choix('Marquer comme non lu', () => d.marquerLu(s, [c], false), icone: CupertinoIcons.circle),
          if (s.locale && avant.length > 1) choix('Marquer comme lu jusqu’ici', () => d.marquerLu(s, avant, true), icone: CupertinoIcons.checkmark_seal),
          choix(c.marque ? 'Retirer le marque-page' : 'Ajouter un marque-page', () => d.marquer(s, c), icone: c.marque ? CupertinoIcons.bookmark_solid : CupertinoIcons.bookmark),
        ]);
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 62),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: context.trait, width: .7), bottom: i == l.length - 1 ? BorderSide(color: context.trait, width: .7) : BorderSide.none)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(c.titre, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, color: c.fini ? context.gris : context.texte)),
              if (sous.isNotEmpty) Text(sous, style: TextStyle(fontSize: 13, color: context.gris)),
            ]),
          ),
          if (s.locale && !c.surPC) Semantics(label: 'Dans iCloud, pas encore sur ce PC', child: Icon(CupertinoIcons.cloud_download, size: 18, color: context.gris)),
          if (c.marque) Padding(padding: const EdgeInsets.only(left: 10), child: Icon(CupertinoIcons.bookmark_fill, size: 16, color: context.accent)),
        ]),
      ),
    );
  }
}
