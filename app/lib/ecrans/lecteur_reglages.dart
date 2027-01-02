// Réglages de lecture : dans le lecteur, à côté de la page, et dans l'onglet Paramètres.
import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/depot.dart';
import '../coeur/mise_en_page.dart';
import 'allure.dart';
import 'commun.dart';
import 'lecteur_vue.dart';
import 'raccourcis.dart';

/// Curseur gardé sur le disque seulement quand il est lâché.
class Curseur extends StatefulWidget {
  const Curseur(this.nom, this.valeur, this.min, this.max, this.fini, {super.key, this.pendant, this.texte});
  final String nom;
  final double valeur, min, max;
  final void Function(double) fini;
  final void Function(double)? pendant;
  final String Function(double)? texte;
  @override
  State<Curseur> createState() => _Curseur();
}

class _Curseur extends State<Curseur> {
  double? en;
  @override
  Widget build(BuildContext context) {
    final v = (en ?? widget.valeur).clamp(widget.min, widget.max);
    return rang(
      widget.nom,
      Row(mainAxisSize: MainAxisSize.min, children: [
        if (widget.texte != null) Text(widget.texte!(v), style: TextStyle(fontSize: 13, color: context.gris)),
        SizedBox(
          width: 170,
          child: CupertinoSlider(
            value: v, min: widget.min, max: widget.max, activeColor: context.accent,
            onChanged: (n) {
              setState(() => en = n);
              widget.pendant?.call(n);
            },
            onChangeEnd: (n) {
              setState(() => en = null);
              widget.fini(n);
            },
          ),
        ),
      ]),
    );
  }
}

class ReglagesLecture extends StatelessWidget {
  const ReglagesLecture({super.key, this.serie, this.filtre, this.souris = true});
  /// Dans les Paramètres, la souris et le clavier ont leur propre rubrique.
  final bool souris;
  /// Série ouverte : son format peut être choisi à part.
  final Serie? serie;
  /// Montre un filtre pendant que son curseur bouge.
  final void Function(String, double)? filtre;

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), c = Confort(d);
    Widget oui(String nom, String cle, [bool defaut = false]) => rang(nom, CupertinoSwitch(value: c.oui(cle, defaut), activeTrackColor: context.accent, onChanged: (v) => d.regler('lecteur.$cle', v)));
    Widget liste(String nom, String cle, Map<String, String> l, String defaut) {
      final v = d.reglage(cle, defaut);
      return Builder(
        builder: (x) => Survol(
          action: () => menu(x, [for (final e in l.entries) choix(e.value, () => d.regler(cle, e.key), icone: e.key == v ? CupertinoIcons.checkmark : null)]),
          child: rang(nom, Flexible(child: Text(l[v] ?? l[defaut]!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: context.accent)))),
        ),
      );
    }

    final modes = {for (final m in Mode.values) m.code: m.nom};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      groupe(context, 'Lecture', [
        if (serie != null) liste('Format de cette série', Confort.cleMode(serie!), {'': 'Comme les autres', ...modes}, ''),
        liste('Format', 'lecteur.mode', {'': 'Automatique', ...modes}, ''),
        liste('Fond', 'lecteur.fond', fonds, 'noir'),
        oui('Masquer les barres en avançant', 'masquer', true),
        oui('Écran toujours allumé', 'eveil', true),
        oui('Sauter les chapitres déjà lus', 'sauter'),
      ], 'En automatique, les pages très hautes s’ouvrent en webtoon, les autres en manga.'),
      groupe(context, 'Luminosité et filtres', [
        Curseur('Assombrir', c.sombre, 0, .85, (v) => d.regler('lecteur.sombre', v), pendant: (v) => filtre?.call('sombre', v)),
        Curseur('Lumière chaude', c.chaud, 0, 1, (v) => d.regler('lecteur.chaud', v), pendant: (v) => filtre?.call('chaud', v)),
        oui('Noir et blanc', 'gris'),
        oui('Couleurs inversées', 'inverse'),
      ]),
      groupe(context, 'Mangas et comics', [
        liste('Disposition', 'lecteur.disposition', {'auto': 'Automatique', 'une': 'Une page', 'deux': 'Deux pages'}, 'auto'),
        oui('Décaler les doubles pages', 'decale'),
        oui('Couper les pages larges', 'couper'),
        if (c.oui('couper')) oui('Couper dans l’autre ordre', 'couperInverse'),
        oui('Rogner les bordures', 'rogner'),
        oui('Animer le changement de page', 'anime', true),
        oui('Sans agrandir au double clic', 'sansDouble'),
        oui('Chapitres enchaînés', 'chaine'),
        Curseur('Pages en avance', c.avance.toDouble(), 1, 10, (v) => d.regler('lecteur.avance', v.round()), texte: (v) => '${v.round()}'),
        Curseur('Défilement automatique', c.secondes.toDouble(), 3, 60, (v) => d.regler('lecteur.secondes', v.round()), texte: (v) => '${v.round()} s'),
      ], 'En automatique, deux pages s’affichent quand la fenêtre est plus large que haute.'),
      groupe(context, 'Webtoons', [
        Curseur('Largeur de la bande', c.largeur, 300, 2000, (v) => d.regler('lecteur.largeur', v), texte: (v) => '${v.round()}'),
        oui('Chapitres à la suite', 'infini', true),
        oui('Barre d’avancement verticale', 'verticale', true),
        Curseur('Vitesse du défilement automatique', c.vitesse.toDouble(), 1, 10, (v) => d.regler('lecteur.vitesse', v.round()), texte: (v) => '${v.round()}'),
      ], 'La largeur se change aussi avec Ctrl et la molette.'),
      if (souris) const GroupeSouris(),
      groupe(context, 'Zones à cliquer', [
        liste('Zones', 'lecteur.zones', zones, 'disabled'),
        liste('Pour les webtoons', 'lecteur.zonesWebtoon', {'=': 'Comme en mode page', ...zones}, '='),
        oui('Inverser les zones', 'zonesInverses'),
      ], 'Sans zone, un clic montre ou cache les barres.'),
    ]);
  }
}

class GroupeSouris extends StatelessWidget {
  const GroupeSouris({super.key});
  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context);
    return groupe(context, 'Souris et clavier', [
      Curseur('Vitesse de la molette', d.reglage('molette', 1.0), .25, 4, (v) => d.regler('molette', (v * 20).round() / 20), texte: (v) => '× ${v.toStringAsFixed(2).replaceFirst('.', ',')}'),
      Survol(action: () => montrerRaccourcis(context), child: rang('Raccourcis clavier', Icon(CupertinoIcons.chevron_forward, size: 16, color: context.gris))),
    ], 'La vitesse compte pour les webtoons, les pages agrandies et les listes. En mode page, un cran tourne toujours une page.');
  }
}
