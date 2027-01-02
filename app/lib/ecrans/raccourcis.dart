// Page des raccourcis clavier : tous listés, et chaque touche peut être changée.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../coeur/depot.dart';
import '../coeur/raccourcis.dart';
import 'allure.dart';
import 'commun.dart';

Raccourcis raccourcisDe(Depot d) => Raccourcis((n) => d.reglage<String?>('touche.$n', null), (n, v) => d.regler('touche.$n', v));

/// Le geste demandé par cette touche, avec Ctrl, Maj et Alt tels qu'ils sont en ce moment.
Geste? gesteDe(Depot d, bool lecteur, KeyEvent e) {
  final h = HardwareKeyboard.instance;
  return raccourcisDe(d).trouver(lecteur, e, ctrl: h.isControlPressed, maj: h.isShiftPressed, alt: h.isAltPressed);
}

Future<void> montrerRaccourcis(BuildContext context) => showGeneralDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: 'Fermer les raccourcis',
      barrierColor: const Color(0x66000000),
      transitionDuration: const Duration(milliseconds: 140),
      transitionBuilder: (_, a, _, c) => FadeTransition(opacity: a, child: c),
      pageBuilder: (_, _, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620, maxHeight: 820), child: const Verre(dense: true, hauteur: double.infinity, rayon: 20, child: PageRaccourcis())),
        ),
      ),
    );

class PageRaccourcis extends StatefulWidget {
  const PageRaccourcis({super.key});
  @override
  State<PageRaccourcis> createState() => _PageRaccourcis();
}

class _PageRaccourcis extends State<PageRaccourcis> {
  final defile = ScrollController(), clavier = FocusNode();
  /// Geste qui attend sa nouvelle touche.
  Geste? attend;
  String? dit;

  @override
  void dispose() {
    defile.dispose();
    clavier.dispose();
    super.dispose();
  }

  KeyEventResult _touche(FocusNode _, KeyEvent e) {
    final g = attend;
    if (e is! KeyDownEvent) return g == null ? KeyEventResult.ignored : KeyEventResult.handled;
    final echap = e.logicalKey == LogicalKeyboardKey.escape;
    if (g == null) {
      if (!echap) return KeyEventResult.ignored;
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    // Échap annule, sauf pour les deux gestes dont c'est la touche de départ
    if (echap && g != Geste.fermer && g != Geste.retour) {
      setState(() => attend = null);
      return KeyEventResult.handled;
    }
    final h = HardwareKeyboard.instance, t = Touche.de(e, ctrl: h.isControlPressed, maj: h.isShiftPressed, alt: h.isAltPressed);
    if (t == null) return KeyEventResult.handled;
    final perd = raccourcisDe(Chez.lire(context)).changer(g, t);
    setState(() {
      attend = null;
      dit = perd == null ? null : '« ${t.nom} » servait à « ${perd.nom} ». C’est maintenant « ${g.nom} ».';
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final r = raccourcisDe(Chez.de(context));
    Widget cle(String t) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(color: context.rempli, borderRadius: BorderRadius.circular(7)),
          child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        );
    Widget ligne(Geste g) {
      final l = r.touches(g);
      return Survol(
        key: ValueKey(g),
        action: () {
          clavier.requestFocus();
          setState(() {
            attend = attend == g ? null : g;
            dit = null;
          });
        },
        child: rang(
          g.nom,
          attend == g
              ? Text('Appuie sur une touche…', style: TextStyle(color: context.accent, fontWeight: FontWeight.w600))
              : Wrap(spacing: 6, children: l.isEmpty ? [Text('Aucune', style: TextStyle(color: context.gris))] : [for (final t in l) cle(t.nom)]),
        ),
      );
    }

    return Focus(
      focusNode: clavier,
      autofocus: true,
      onKeyEvent: _touche,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
          child: Row(children: [const Expanded(child: Text('Raccourcis clavier', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))), Rond(CupertinoIcons.xmark, 'Fermer', (_) => Navigator.pop(context))]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Align(alignment: Alignment.centerLeft, child: Text(dit ?? 'Clique sur une ligne, puis appuie sur la nouvelle touche. Échap annule.', style: TextStyle(fontSize: 13, color: dit == null ? context.gris : context.accent))),
        ),
        Expanded(
          child: Molette(
            controller: defile,
            child: SingleChildScrollView(
              controller: defile,
              physics: const SansAttente(),
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                groupe(context, 'Dans le lecteur', [for (final g in Geste.values) if (g.lecteur) ligne(g)]),
                groupe(context, 'Dans le reste de l’app', [for (final g in Geste.values) if (!g.lecteur) ligne(g)]),
                groupe(context, 'À la souris', [
                  rang('Agrandir ou réduire', cle('Ctrl + molette')),
                  rang('Agrandir une page, ou la remettre', cle('Double clic')),
                  rang('Montrer ou cacher les barres', cle('Clic')),
                  rang('Revenir en arrière', cle('Bouton retour')),
                  rang('Menu d’une série ou d’un chapitre', cle('Clic droit')),
                ], 'Ces gestes ne se changent pas.'),
                if (r.change) Center(child: CupertinoButton(onPressed: r.remettre, child: Text('Remettre les touches de départ', style: TextStyle(color: context.accent)))),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
