// Allure commune : couleurs, verre, boutons ronds, menus et défilement. Reprend l'iPad.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'commun.dart';

extension Teintes on BuildContext {
  bool get sombre => CupertinoTheme.brightnessOf(this) == Brightness.dark;
  /// Couleur choisie dans les Paramètres.
  Color get accent => CupertinoTheme.of(this).primaryColor;
  Color get fond => sombre ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
  Color get carte => sombre ? const Color(0xFF1C1C1E) : const Color(0xFFF2F2F7);
  Color get texte => sombre ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
  Color get gris => sombre ? const Color(0xFF98989F) : const Color(0xFF6E6E73);
  Color get trait => sombre ? const Color(0xFF38383A) : const Color(0xFFD9D9DE);
  Color get rempli => sombre ? const Color(0x52787880) : const Color(0x29787880);
}

/// Verre : ce qui passe dessous est flouté, comme sur l'iPad.
class Verre extends StatelessWidget {
  const Verre({super.key, required this.child, this.padding = EdgeInsets.zero, this.hauteur = 44, this.rayon = 22, this.dense = false});
  final Widget child;
  /// Posé sur une page de manga, qui peut être toute blanche.
  final bool dense;
  final EdgeInsets padding;
  final double? hauteur;
  final double rayon;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(rayon),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            height: hauteur,
            padding: padding,
            decoration: BoxDecoration(
              color: context.sombre ? Color(dense ? 0xE0232325 : 0x992C2C2E) : Color(dense ? 0xE6F7F7F9 : 0xB3F7F7F9),
              borderRadius: BorderRadius.circular(rayon),
              border: Border.all(color: context.sombre ? const Color(0x33FFFFFF) : const Color(0x1F000000), width: .7),
            ),
            child: child,
          ),
        ),
      );
}

class Rond extends StatelessWidget {
  const Rond(this.icone, this.nom, this.action, {super.key, this.long, this.couleur});
  final IconData icone;
  final String nom;
  final void Function(BuildContext) action;
  /// Appui long, ou clic droit.
  final void Function(BuildContext)? long;
  final Color? couleur;
  @override
  Widget build(BuildContext context) => Semantics(
        label: nom,
        button: true,
        child: GestureDetector(
          onSecondaryTap: long == null ? null : () => long!(context),
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(44, 44),
            onPressed: () => action(context),
            onLongPress: long == null ? null : () => long!(context),
            child: Icon(icone, size: 21, color: couleur ?? context.texte),
          ),
        ),
      );
}

typedef Choix = ({String nom, IconData? icone, bool rouge, VoidCallback? action});
Choix choix(String nom, VoidCallback? action, {IconData? icone, bool rouge = false}) => (nom: nom, icone: icone, rouge: rouge, action: action);

/// Menu posé à l'endroit du clic.
Future<void> menu(BuildContext context, List<Choix> l, {Offset? ou, String? titre}) {
  final b = context.findRenderObject()! as RenderBox, e = MediaQuery.sizeOf(context);
  final p = ou ?? b.localToGlobal(Offset(0, b.size.height + 6)), h = l.length * 42.0 + (titre == null ? 12 : 54);
  return showGeneralDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Fermer le menu',
    barrierColor: const Color(0x00000000),
    transitionDuration: const Duration(milliseconds: 120),
    transitionBuilder: (_, a, _, c) => FadeTransition(opacity: a, child: c),
    pageBuilder: (c, _, _) => Stack(children: [
      Positioned(
        left: p.dx.clamp(8.0, math.max(8.0, e.width - 308)),
        top: p.dy.clamp(8.0, math.max(8.0, e.height - h - 8)),
        width: 300,
        child: Verre(
          hauteur: null,
          rayon: 14,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (titre != null) Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 8), child: Text(titre, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: context.gris))),
            for (final x in l)
              Survol(
                action: x.action == null
                    ? null
                    : () {
                        Navigator.of(c, rootNavigator: true).pop();
                        x.action!();
                      },
                child: Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(children: [
                    Expanded(child: Text(x.nom, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: x.action == null ? context.gris : x.rouge ? CupertinoColors.systemRed.resolveFrom(context) : context.texte))),
                    if (x.icone != null) Icon(x.icone, size: 18, color: x.rouge ? CupertinoColors.systemRed.resolveFrom(context) : context.texte),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    ]),
  );
}

Future<bool> confirmer(BuildContext context, String titre, String texte, String oui) async =>
    await showCupertinoDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (c) => CupertinoAlertDialog(title: Text(titre), content: Text(texte), actions: [
        CupertinoDialogAction(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
        CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(c, true), child: Text(oui)),
      ]),
    ) ??
    false;

Future<void> dire(BuildContext context, String titre, [String texte = '']) => showCupertinoDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (c) => CupertinoAlertDialog(title: Text(titre), content: texte.isEmpty ? null : Text(texte), actions: [CupertinoDialogAction(onPressed: () => Navigator.pop(c), child: const Text('OK'))]),
    );

/// Ligne qui s'éclaire sous la souris.
class Survol extends StatefulWidget {
  const Survol({super.key, required this.child, this.action, this.menu});
  final Widget child;
  final VoidCallback? action;
  final void Function(BuildContext, Offset)? menu;
  @override
  State<Survol> createState() => _Survol();
}

class _Survol extends State<Survol> {
  bool dessus = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: widget.action == null ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => dessus = true),
        onExit: (_) => setState(() => dessus = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.action,
          onSecondaryTapUp: widget.menu == null ? null : (d) => widget.menu!(context, d.globalPosition),
          onLongPressStart: widget.menu == null ? null : (d) => widget.menu!(context, d.globalPosition),
          child: ColoredBox(color: dessus && (widget.action != null || widget.menu != null) ? context.rempli.withValues(alpha: .12) : const Color(0x00000000), child: widget.child),
        ),
      );
}

/// Molette douce : Flutter saute d'un cran à l'autre sous Windows, ici le mouvement glisse.
class Molette extends StatefulWidget {
  const Molette({super.key, required this.controller, required this.child, this.barre = true, this.axe = Axis.vertical, this.inverse = false, this.zoom, this.bouge});
  final ScrollController controller;
  final Widget child;
  final bool barre, inverse;
  final Axis axe;
  /// Molette avec Ctrl, ou deux doigts qui s'écartent.
  final void Function(double)? zoom;
  final VoidCallback? bouge;
  @override
  State<Molette> createState() => MoletteState();
}

class MoletteState extends State<Molette> with SingleTickerProviderStateMixin {
  late final Ticker horloge = createTicker(avancer);
  double cible = 0;
  Duration avant = Duration.zero;

  void pousser(double d) {
    if (!widget.controller.hasClients) return;
    final p = widget.controller.position;
    if (!horloge.isActive) {
      cible = p.pixels;
      avant = Duration.zero;
      horloge.start();
    }
    cible = (cible + d).clamp(0.0, p.maxScrollExtent);
  }

  /// Le contenu a changé de place : l'écran doit montrer la même chose qu'avant.
  void decaler(double d) {
    cible += d;
    widget.controller.position.correctBy(d);
  }

  void arreter() => horloge.stop();

  void _main(Offset d) {
    widget.bouge?.call();
    pousser(widget.axe == Axis.vertical ? -d.dy : widget.inverse ? d.dx : -d.dx);
  }

  void avancer(Duration t) {
    final dt = (t - avant).inMicroseconds / 1e6;
    avant = t;
    if (!widget.controller.hasClients) return horloge.stop();
    final p = widget.controller.position;
    cible = cible.clamp(0.0, p.maxScrollExtent);
    final reste = cible - p.pixels;
    if (reste.abs() < .5) {
      p.jumpTo(cible);
      return horloge.stop();
    }
    p.jumpTo(p.pixels + reste * (1 - math.exp(-dt * 13)));
  }

  @override
  void dispose() {
    horloge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent) return;
        if (widget.zoom != null && HardwareKeyboard.instance.isControlPressed) return widget.zoom!(e.scrollDelta.dy);
        widget.bouge?.call();
        pousser(e.scrollDelta.dy * 1.6 * vitesseMolette(context));
      },
      onPointerPanZoomUpdate: (e) => _main(e.panDelta),
      onPointerMove: (e) {
        if (e.kind == PointerDeviceKind.touch) _main(e.delta);
      },
      child: widget.child,
    );
    return widget.barre ? CupertinoScrollbar(controller: widget.controller, child: l) : l;
  }
}

/// Choisie dans les réglages de lecture, et valable dans toute l'app.
double vitesseMolette(BuildContext c) => Chez.lire(c).reglage('molette', 1.0);

/// Flutter attend la fin d'un défilement rapide pour charger les images : ici, jamais.
class SansAttente extends NeverScrollableScrollPhysics {
  const SansAttente({super.parent});
  @override
  SansAttente applyTo(ScrollPhysics? ancestor) => SansAttente(parent: buildParent(ancestor));
  @override
  bool recommendDeferredLoading(double velocity, ScrollMetrics metrics, BuildContext context) => false;
}

class Vide extends StatelessWidget {
  const Vide(this.icone, this.titre, this.texte, {super.key, this.bouton});
  final IconData icone;
  final String titre, texte;
  final Widget? bouton;
  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icone, size: 52, color: context.gris),
            const SizedBox(height: 14),
            Text(titre, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(texte, textAlign: TextAlign.center, style: TextStyle(color: context.gris)),
            if (bouton != null) Padding(padding: const EdgeInsets.only(top: 18), child: bouton),
          ]),
        ),
      );
}
