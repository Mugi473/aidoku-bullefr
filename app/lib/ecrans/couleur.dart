// Couleur du thème : une palette, ou une couleur à soi. Mêmes couleurs et même règle de lisibilité que ThemeColor.swift.
import 'package:cupertino_ui/cupertino_ui.dart';

import 'allure.dart';
import 'commun.dart';

const rose = Color(0xFFEC445A);
const palette = <String, (String, Color)>{
  'rose': ('Rose', rose),
  'rouge': ('Rouge', Color(0xFFD92D20)),
  'orange': ('Orange', Color(0xFFF07818)),
  'ambre': ('Ambre', Color(0xFFD09000)),
  'vert': ('Vert', Color(0xFF2FA84F)),
  'turquoise': ('Turquoise', Color(0xFF12A5A0)),
  'bleu': ('Bleu', Color(0xFF2F7FF0)),
  'indigo': ('Indigo', Color(0xFF6C69EC)),
  'violet': ('Violet', Color(0xFFA855E0)),
  'gris': ('Gris', Color(0xFF8E8E93)),
};

/// Le blanc des boutons doit se lire dessus, et la couleur se voir sur fond noir.
Color lisible(Color c) {
  for (var i = 0; i < 80 && c.computeLuminance() > .40; i++) {
    c = Color.lerp(c, const Color(0xFF000000), .05)!;
  }
  for (var i = 0; i < 80 && c.computeLuminance() < .08; i++) {
    c = Color.lerp(c, const Color(0xFFFFFFFF), .05)!;
  }
  return c;
}

Color couleurTheme(String choix) {
  final p = palette[choix];
  if (p != null) return p.$2;
  final n = RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(choix) ? int.parse(choix.substring(1), radix: 16) : null;
  return n == null ? rose : lisible(Color(0xFF000000 | n));
}

String enTexte(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Pastilles de la palette, et la dernière pour une couleur à soi.
class ChoixCouleur extends StatelessWidget {
  const ChoixCouleur({super.key});
  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), choisi = d.reglage('couleur', 'rose'), sien = !palette.containsKey(choisi);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Wrap(spacing: 12, runSpacing: 12, children: [
        for (final p in palette.entries) pastille(context, p.value.$1, p.value.$2, p.key == choisi, () => d.regler('couleur', p.key)),
        pastille(context, 'Autre couleur', sien ? couleurTheme(choisi) : null, sien, () => _autre(context)),
      ]),
    );
  }

  Widget pastille(BuildContext context, String nom, Color? c, bool choisie, VoidCallback action) => Semantics(
        label: nom,
        button: true,
        selected: choisie,
        child: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(42, 42),
          onPressed: action,
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(width: 2.5, color: choisie ? context.texte : const Color(0x00000000))),
            padding: const EdgeInsets.all(3),
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: c, gradient: c == null ? SweepGradient(colors: [for (var i = 0; i <= 6; i++) HSVColor.fromAHSV(1, i * 60 % 360, .75, .95).toColor()]) : null),
              child: choisie ? const Icon(CupertinoIcons.checkmark, size: 17, color: CupertinoColors.white) : null,
            ),
          ),
        ),
      );

  Future<void> _autre(BuildContext context) {
    final d = Chez.lire(context);
    var c = HSVColor.fromColor(couleurTheme(d.reglage('couleur', 'rose')));
    return showCupertinoDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (x) => StatefulBuilder(builder: (x, maj) {
        final vue = lisible(c.toColor());
        Widget curseur(String nom, double v, double max, HSVColor Function(double) f) => Row(children: [
              SizedBox(width: 84, child: Text(nom, textAlign: TextAlign.left)),
              Expanded(child: CupertinoSlider(value: v, max: max, activeColor: vue, onChanged: (n) => maj(() => c = f(n)))),
            ]);
        return CupertinoAlertDialog(
          title: const Text('Autre couleur'),
          content: Column(children: [
            Container(
              height: 44,
              margin: const EdgeInsets.symmetric(vertical: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: vue, borderRadius: BorderRadius.circular(22)),
              child: const Text('Continuer la lecture', style: TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w500)),
            ),
            curseur('Teinte', c.hue, 359, (n) => c.withHue(n)),
            curseur('Intensité', c.saturation, 1, (n) => c.withSaturation(n)),
            curseur('Clarté', c.value, 1, (n) => c.withValue(n)),
          ]),
          actions: [
            CupertinoDialogAction(onPressed: () => Navigator.pop(x), child: const Text('Annuler')),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () {
                Navigator.pop(x);
                d.regler('couleur', enTexte(vue));
              },
              child: const Text('OK'),
            ),
          ],
        );
      }),
    );
  }
}
