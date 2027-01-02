// Onglet Paramètres, comme sur l'iPad : les rubriques à gauche, leur contenu à droite, chacun défile seul.
// Dans une petite fenêtre, une seule colonne, comme sur l'iPhone. Seul ce qui marche déjà est montré.
import 'package:cupertino_ui/cupertino_ui.dart';

import 'allure.dart';
import 'commun.dart';
import 'couleur.dart';
import 'lecteur_reglages.dart';
import 'liaison.dart';
import 'traducteur.dart';

const version = '1.6.0';

/// Mêmes noms, icônes et ordre que l'iPad.
enum Rubrique {
  apparence('Apparence', CupertinoIcons.textformat_size, Color(0xFF0A84FF)),
  bibliotheque('Bibliothèque', CupertinoIcons.book_fill, Color(0xFFFF3B30)),
  lecteur('Lecteur', CupertinoIcons.book, Color(0xFF34C759)),
  traduction('Traduction en français', CupertinoIcons.captions_bubble_fill, Color(0xFFAF52DE)),
  liaison('Liaison iPad et iPhone', CupertinoIcons.device_phone_portrait, Color(0xFF30B0C7)),
  synchro('Synchronisation iCloud', CupertinoIcons.cloud_fill, Color(0xFF0A84FF)),
  souris('Souris et clavier', CupertinoIcons.keyboard, Color(0xFFFF9500)),
  apropos('À propos', CupertinoIcons.info_circle_fill, Color(0xFF8E8E93));

  const Rubrique(this.nom, this.icone, this.couleur);
  final String nom;
  final IconData icone;
  final Color couleur;
}

class Reglages extends StatefulWidget {
  const Reglages({super.key, required this.choisirDossier});
  final VoidCallback choisirDossier;
  @override
  State<Reglages> createState() => ReglagesState();
}

class ReglagesState extends State<Reglages> {
  final defile = ScrollController(), defileMenu = ScrollController();
  /// Rien de choisi : la grande fenêtre montre la première rubrique, la petite montre le menu.
  Rubrique? choisie;

  void choisir(Rubrique? r) => setState(() => choisie = r);

  @override
  void dispose() {
    defile.dispose();
    defileMenu.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        if (c.maxWidth < 760) return choisie == null ? menu(context, null) : contenu(context, choisie!, seule: true);
        final r = choisie ?? Rubrique.values.first;
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(width: (c.maxWidth * .32).clamp(270, 360), child: menu(context, r)),
          Container(width: .7, color: context.trait),
          Expanded(child: contenu(context, r)),
        ]);
      });

  Widget colonne(ScrollController s, List<Widget> l, {Key? key}) => Molette(
        key: key,
        controller: s,
        child: SingleChildScrollView(
          controller: s,
          physics: const SansAttente(),
          padding: const EdgeInsets.fromLTRB(16, 84, 16, 90),
          child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: l))),
        ),
      );

  Widget menu(BuildContext context, Rubrique? ouverte) => colonne(defileMenu, key: const ValueKey('menu'), [
        const Padding(padding: EdgeInsets.fromLTRB(14, 0, 14, 14), child: Text('Paramètres', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700))),
        for (final r in Rubrique.values)
          if (r != Rubrique.traduction && r != Rubrique.liaison || Chez.moteur(context) != null)
            Semantics(
              button: true,
              selected: r == ouverte,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: ColoredBox(
                    color: r == ouverte ? context.rempli : const Color(0x00000000),
                    child: Survol(
                      action: () => choisir(r),
                      child: Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(children: [
                          Container(width: 29, height: 29, decoration: BoxDecoration(color: r.couleur, borderRadius: BorderRadius.circular(7)), child: Icon(r.icone, size: 18, color: const Color(0xFFFFFFFF))),
                          const SizedBox(width: 14),
                          Expanded(child: Text(r.nom, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          if (ouverte == null) Icon(CupertinoIcons.chevron_forward, size: 16, color: context.gris),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
      ]);

  Widget contenu(BuildContext context, Rubrique r, {bool seule = false}) => colonne(defile, key: ValueKey(r), [
        if (seule)
          Align(
            alignment: Alignment.centerLeft,
            child: CupertinoButton(
              padding: EdgeInsets.zero,
              onPressed: () => choisir(null),
              child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(CupertinoIcons.chevron_back, size: 20, color: context.accent), Text('Paramètres', style: TextStyle(color: context.accent))]),
            ),
          ),
        // le titre ne répète pas le nom lu dans le menu pour les lecteurs d'écran
        ExcludeSemantics(child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 18), child: Text(r.nom, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)))),
        ...groupes(context, r),
      ]);

  List<Widget> groupes(BuildContext context, Rubrique r) {
    final d = Chez.de(context);
    return switch (r) {
      Rubrique.apparence => [
          groupe(context, 'Apparence', [
            rang('Thème', CupertinoSlidingSegmentedControl<String>(
              groupValue: d.reglage('theme', 'systeme'),
              onValueChanged: (v) => d.regler('theme', v),
              children: {for (final (k, n) in [('systeme', 'Windows'), ('clair', 'Clair'), ('sombre', 'Sombre')]) k: Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text(n, style: const TextStyle(fontSize: 13)))},
            )),
          ]),
          groupe(context, 'Couleur du thème', [const ChoixCouleur()], 'Boutons, nombre de chapitres à lire et onglet ouvert prennent cette couleur.'),
        ],
      Rubrique.bibliotheque => [
          groupe(context, 'CBZ', [
            rang('Dossier des CBZ', CupertinoButton(padding: EdgeInsets.zero, onPressed: widget.choisirDossier, child: Text('Changer', style: TextStyle(color: context.accent)))),
          ], '${d.dossierCbz.replaceAll('/', r'\')}\nUn dossier par série. Les CBZ que tu ajoutes y sont copiés.'),
        ],
      Rubrique.lecteur => [const ReglagesLecture(souris: false)],
      Rubrique.traduction => [if (Chez.moteur(context) != null) const ReglagesTraduction()],
      Rubrique.liaison => [if (Chez.moteur(context) != null) const ReglagesLiaison()],
      Rubrique.synchro => [
          groupe(context, 'Synchronisation', [
            rang('Synchroniser avec l’iPad et l’iPhone', CupertinoSwitch(value: d.synchro, activeTrackColor: context.accent, onChanged: (v) => d.regler('synchro', v))),
            if (d.synchro) rang('Dossier iCloud', valeur(d.partage == null ? 'Introuvable' : 'Trouvé')),
            if (d.synchro)
              for (final a in d.appareils) rang(a.nom, valeur('Dernière lecture : ${jour(a.date)} ${heure(a.date)}')),
          ], d.erreur ?? 'Bibliothèque, avancée et marque-pages passent par iCloud, et directement par le PC à la maison.'),
        ],
      Rubrique.souris => [const GroupeSouris()],
      Rubrique.apropos => [groupe(context, 'Yomibulle', [rang('Version', valeur(version))])],
    };
  }

  Widget valeur(String t) => Flexible(child: Text(t, textAlign: TextAlign.right, style: TextStyle(color: context.gris)));
}
