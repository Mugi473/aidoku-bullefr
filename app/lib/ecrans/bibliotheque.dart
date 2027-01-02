// Onglet Bibliothèque : couvertures, catégories, tri, et recherche dans les séries.
import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/cbz.dart';
import '../coeur/depot.dart';
import 'allure.dart';
import 'commun.dart';

const tris = {'titre': 'Titre', 'lecture': 'Dernière lecture', 'ajout': 'Date d’ajout', 'nonlus': 'Chapitres non lus'};

List<Serie> trier(List<Serie> l, String tri) => [...l]..sort((a, b) {
    final t = ordreNaturel(a.titre, b.titre);
    final c = switch (tri) { 'lecture' => b.derniere.compareTo(a.derniere), 'ajout' => b.ajout.compareTo(a.ajout), 'nonlus' => b.nonLus.compareTo(a.nonLus), _ => t };
    return c == 0 ? t : c;
  });

class Bibliotheque extends StatefulWidget {
  const Bibliotheque({super.key, required this.ouvrir, required this.ajouter, this.recherche});
  final void Function(Serie) ouvrir;
  final VoidCallback ajouter;
  /// Texte cherché. Rien : la bibliothèque entière.
  final String? recherche;
  @override
  State<Bibliotheque> createState() => BibliothequeState();
}

class BibliothequeState extends State<Bibliotheque> {
  final defile = ScrollController();
  String? categorie;

  @override
  void dispose() {
    defile.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), q = widget.recherche?.trim().toLowerCase();
    if (!d.pret) return const Center(child: CupertinoActivityIndicator());
    final noms = ({for (final s in d.series) ...s.categories}).toList()..sort();
    final c = noms.contains(categorie) ? categorie : null;
    final l = q == null ? trier([for (final s in d.series) if (c == null || s.categories.contains(c)) s], d.reglage('tri', 'titre')) : trier([for (final s in d.toutes) if (q.isNotEmpty && s.titre.toLowerCase().contains(q) && (s.gardee || s.locale)) s], 'titre');
    final ajout = CupertinoButton(color: context.accent, borderRadius: BorderRadius.circular(22), onPressed: widget.ajouter, child: const Text('Ajouter des CBZ', style: TextStyle(color: CupertinoColors.white)));
    if (l.isEmpty) {
      return q == null
          ? Vide(CupertinoIcons.book, 'Bibliothèque vide', 'Ajoute des CBZ, ou relie ton iPad : ses séries arriveront ici.', bouton: ajout)
          : Vide(CupertinoIcons.search, q.isEmpty ? 'Recherche' : 'Aucun résultat', q.isEmpty ? 'Cherche une série de ta bibliothèque.' : 'Aucune série ne porte ce nom.');
    }
    return Molette(
      controller: defile,
      child: CustomScrollView(controller: defile, physics: const SansAttente(), scrollCacheExtent: const ScrollCacheExtent.pixels(900), slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(20, q == null ? 74 : 124, 20, 0),
          sliver: SliverToBoxAdapter(
            child: q != null || noms.isEmpty
                ? const SizedBox(height: 8)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Wrap(spacing: 8, runSpacing: 8, children: [for (final n in [null, ...noms]) puce(n, n == c)]),
                  ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 90),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 190, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 2 / 3),
            itemCount: l.length,
            itemBuilder: (_, i) => Case(l[i], () => widget.ouvrir(l[i]), key: ValueKey(l[i].cle)),
          ),
        ),
      ]),
    );
  }

  Widget puce(String? n, bool choisie) => CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        minimumSize: const Size(0, 32),
        borderRadius: BorderRadius.circular(16),
        color: choisie ? context.accent : context.rempli,
        onPressed: () => setState(() => categorie = n),
        child: Text(n ?? 'Tout', style: TextStyle(fontSize: 14, color: choisie ? CupertinoColors.white : context.texte)),
      );
}

class Case extends StatefulWidget {
  const Case(this.serie, this.action, {super.key});
  final Serie serie;
  final VoidCallback action;
  @override
  State<Case> createState() => _Case();
}

class _Case extends State<Case> {
  bool dessus = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => dessus = true),
        onExit: (_) => setState(() => dessus = false),
        child: GestureDetector(
          onTap: widget.action,
          onSecondaryTapUp: (d) => menuSerie(context, widget.serie, d.globalPosition),
          onLongPressStart: (d) => menuSerie(context, widget.serie, d.globalPosition),
          child: AnimatedScale(
            scale: dessus ? 1.03 : 1,
            duration: const Duration(milliseconds: 140),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(fit: StackFit.expand, children: [
                Couverture(widget.serie),
                const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.center, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xCC000000)]))),
                Positioned(left: 9, right: 9, bottom: 8, child: Text(widget.serie.titre, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, color: CupertinoColors.white))),
                if (widget.serie.nonLus > 0)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(color: context.accent, borderRadius: BorderRadius.circular(6)),
                      child: Text('${widget.serie.nonLus}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: CupertinoColors.white)),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      );
}
