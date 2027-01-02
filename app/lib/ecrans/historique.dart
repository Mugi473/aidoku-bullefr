// Onglet Historique : ce qui a été lu, sur n'importe quel appareil, rangé par jour.
import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/depot.dart';
import '../coeur/synchro.dart';
import 'allure.dart';
import 'commun.dart';

class Historique extends StatefulWidget {
  const Historique({super.key, required this.ouvrir});
  final void Function(Serie) ouvrir;
  @override
  State<Historique> createState() => _Historique();
}

class _Historique extends State<Historique> {
  final defile = ScrollController();
  @override
  void dispose() {
    defile.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context);
    if (!d.pret) return const Center(child: CupertinoActivityIndicator());
    if (d.historique.isEmpty) return const Vide(CupertinoIcons.book_fill, 'Pas d’historique', 'L’historique de lecture apparaîtra ici.');
    final lignes = <Object>[];
    String? avant;
    for (final p in d.historique) {
      final j = jour(deApple(p.lecture.date));
      if (j != avant) lignes.add(avant = j);
      lignes.add(p);
    }
    return Molette(
      controller: defile,
      child: ListView.builder(
        controller: defile,
        physics: const SansAttente(),
        padding: const EdgeInsets.fromLTRB(0, 74, 0, 90),
        itemCount: lignes.length,
        itemBuilder: (_, i) => switch (lignes[i]) {
          final String j => Padding(padding: const EdgeInsets.fromLTRB(20, 18, 20, 8), child: Text(j, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
          final Passage p => ligne(p),
          _ => const SizedBox(),
        },
      ),
    );
  }

  Widget ligne(Passage p) {
    final l = p.lecture;
    return Survol(
      action: () => widget.ouvrir(p.serie),
      menu: (c, ou) => menu(c, ou: ou, titre: p.serie.titre, [
        choix('Retirer de l’historique', () => Chez.lire(c).effacerHistorique(p), icone: CupertinoIcons.trash, rouge: true),
        choix('Retirer toute la série de l’historique', () async {
          final ok = await confirmer(c, 'Effacer l’avancée de « ${p.serie.titre} » ?', 'Tous ses chapitres redeviennent non lus${Chez.lire(c).synchro ? ', aussi sur ton iPad et ton iPhone' : ''}.', 'Effacer');
          if (ok && c.mounted) await Chez.lire(c).effacerHistorique(p, toute: true);
        }, icone: CupertinoIcons.trash, rouge: true),
      ]),
      child: Container(
        margin: const EdgeInsets.only(left: 20),
        padding: const EdgeInsets.fromLTRB(0, 8, 20, 8),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.trait, width: .7))),
        child: Row(children: [
          ClipRRect(borderRadius: BorderRadius.circular(5), child: SizedBox(width: 56, height: 84, child: Couverture(p.serie, largeur: 160))),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.serie.titre, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
              const SizedBox(height: 4),
              Text(l.fini || l.page <= 0 ? p.titre : '${p.titre} - Page ${l.page}${l.total > 0 ? ' sur ${l.total}' : ''}', style: TextStyle(fontSize: 14, color: context.gris)),
            ]),
          ),
          Text(heure(deApple(l.date)), style: TextStyle(fontSize: 13, color: context.gris)),
        ]),
      ),
    );
  }
}
