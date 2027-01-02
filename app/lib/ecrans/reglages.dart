// Onglet Paramètres. Seul ce qui marche déjà est montré.
import 'package:cupertino_ui/cupertino_ui.dart';

import 'allure.dart';
import 'commun.dart';
import 'couleur.dart';

const version = '1.6.0';

class Reglages extends StatefulWidget {
  const Reglages({super.key, required this.choisirDossier});
  final VoidCallback choisirDossier;
  @override
  State<Reglages> createState() => _Reglages();
}

class _Reglages extends State<Reglages> {
  final defile = ScrollController();
  @override
  void dispose() {
    defile.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), theme = d.reglage('theme', 'systeme');
    return Molette(
      controller: defile,
      child: SingleChildScrollView(
        controller: defile,
        physics: const SansAttente(),
        padding: const EdgeInsets.fromLTRB(20, 84, 20, 90),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              groupe('Synchronisation', [
                rang('Synchroniser avec l’iPad et l’iPhone', CupertinoSwitch(value: d.synchro, activeTrackColor: context.accent, onChanged: (v) => d.regler('synchro', v))),
                if (d.synchro) rang('Dossier iCloud', valeur(d.partage == null ? 'Introuvable' : 'Trouvé')),
                if (d.synchro)
                  for (final a in d.appareils) rang(a.nom, valeur('Dernière lecture : ${jour(a.date)} ${heure(a.date)}')),
              ], d.erreur ?? 'Bibliothèque, avancée et marque-pages passent par iCloud, et directement par le PC à la maison.'),
              groupe('CBZ', [
                rang('Dossier des CBZ', CupertinoButton(padding: EdgeInsets.zero, onPressed: widget.choisirDossier, child: Text('Changer', style: TextStyle(color: context.accent)))),
              ], '${d.dossierCbz.replaceAll('/', r'\')}\nUn dossier par série. Les CBZ que tu ajoutes y sont copiés.'),
              groupe('Apparence', [
                rang('Thème', CupertinoSlidingSegmentedControl<String>(
                  groupValue: theme,
                  onValueChanged: (v) => d.regler('theme', v),
                  children: {for (final (k, n) in [('systeme', 'Windows'), ('clair', 'Clair'), ('sombre', 'Sombre')]) k: Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text(n, style: const TextStyle(fontSize: 13)))},
                )),
              ]),
              groupe('Couleur du thème', [const ChoixCouleur()], 'Boutons, nombre de chapitres à lire et onglet ouvert prennent cette couleur.'),
              groupe('À propos', [rang('Version', valeur(version))]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget valeur(String t) => Flexible(child: Text(t, textAlign: TextAlign.right, style: TextStyle(color: context.gris)));
  Widget rang(String n, Widget w) => Container(
        constraints: const BoxConstraints(minHeight: 50),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Flexible(child: Text(n)), const SizedBox(width: 12), w]),
      );
  Widget groupe(String titre, List<Widget> l, [String? note]) => Padding(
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
}

