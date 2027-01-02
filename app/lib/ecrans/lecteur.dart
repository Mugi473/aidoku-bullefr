// Le lecteur : ouvre un chapitre, pose les barres autour, répond au clavier et garde l'avancée.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../coeur/depot.dart';
import '../coeur/mise_en_page.dart';
import '../coeur/raccourcis.dart';
import '../coeur/seance.dart';
import '../coeur/tampon.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'commun.dart';
import 'lecteur_bande.dart';
import 'lecteur_pages.dart';
import 'lecteur_reglages.dart';
import 'lecteur_vue.dart';
import 'raccourcis.dart';
import 'traducteur.dart';

const fenetre = MethodChannel('yomibulle/fenetre');

Future<void> lire(BuildContext context, Serie s, Chapitre c) async {
  final d = Chez.lire(context);
  d.enLecture = true;
  await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 160),
    reverseTransitionDuration: const Duration(milliseconds: 120),
    pageBuilder: (_, _, _) => Lecteur(s, s.chapitres.indexWhere((x) => x.id == c.id)),
    transitionsBuilder: (_, a, _, w) => FadeTransition(opacity: a, child: w),
  ));
  d.enLecture = false;
  await d.relire();
}

class Lecteur extends StatefulWidget {
  const Lecteur(this.serie, this.rang, {super.key});
  final Serie serie;
  final int rang;
  @override
  State<Lecteur> createState() => LecteurState();
}

class LecteurState extends State<Lecteur> {
  late final Depot depot = Chez.lire(context);
  late final seance = Seance(depot, widget.serie);
  late final Images images = Tampon((k, l) async {
    final o = await seance.ouvrir(k.$1);
    final rogner = !mode.bande && confort.rogner, f = traduit ? moteur?.page(o.chapitre.id, k.$2 + 1)?.fichier : null;
    if (f != null) {
      try {
        return await chargerPage(await File(f).readAsBytes(), l, rogner: rogner);
      } catch (_) {} // effacée entre-temps : l'originale reste lisible
    }
    return chargerPage(await octetsPage(o.chapitre.chemin!, o.pages[k.$2]), l, rogner: rogner);
  }, (i) => i.image.dispose());
  /// Changée à chaque chapitre ou réglage qui refait la vue ; la même quand un filtre s'ajoute autour.
  GlobalKey cle = GlobalKey();
  final clavier = FocusNode(), essai = ValueNotifier<(String, double)?>(null);
  Confort get confort => Confort(depot);
  VueLecteur? get vue => cle.currentState as VueLecteur?;

  Mode mode = Mode.manga;
  ChapitreOuvert? ouvert;
  Object? erreur;
  late int demande = widget.rang;
  int fois = 0;
  bool barres = true, plein = false, auto = false, souris = true, panneau = false;
  Timer? cache;

  @override
  void initState() {
    super.initState();
    moteur = Chez.moteur(context);
    moteur?.change = (c, i) {
      final r = seance.chapitres.indexWhere((x) => x.id == c);
      if (r >= 0 && traduit) images.refaireUne((r, i - 1));
    };
    unawaited(ouvrir(widget.rang));
    seance.addListener(_actif);
    seance.addListener(_demander);
    _actif();
  }

  Traduction? moteur;
  bool get traduit => moteur != null && traduite(depot, widget.serie);
  Object? _demandee;
  final _suivants = <int, ChapitreOuvert>{};

  /// Dit au moteur ce qui est à l'écran et ce qui vient après.
  void _demander() {
    final m = moteur, o = seance.ouvert;
    if (m == null || !mounted) return;
    if (!traduit || ouvert == null || o == null) {
      if (_demandee != null) m.lire(null);
      _demandee = null;
      return;
    }
    final t = EnAvance(depot, m.choisi), v = seance.voisin(o.rang, 1);
    ChapitreOuvert? s;
    if (v != null && seance.chapitres[v].surPC) {
      s = _suivants[v];
      if (s == null) {
        unawaited(seance.ouvrir(v).then((x) {
          _suivants[v] = x;
          _demander();
        }, onError: (_) {}));
      }
    }
    final q = (o.rang, seance.page, math.max(seance.page, seance.fin), s?.rang, mode == Mode.webtoon, t);
    if (q == _demandee) return;
    _demandee = q;
    m.lire({
      'chaps': [for (final c in [o, ?s]) {
        'id': c.chapitre.id, 'cbz': c.chapitre.chemin, 'serie': widget.serie.titre, 'chap': c.chapitre.titre, 'mode': mode == Mode.webtoon ? 'w' : mode.versGauche ? 'm' : 'c',
        'pages': [for (final p in c.pages) {'debut': p.debut, 'taille': p.taille, 'compresse': p.compresse}],
      }],
      'c': o.chapitre.id, 'de': q.$2 + 1, 'a': math.min(q.$3, o.total - 1) + 1,
      'avance': mode == Mode.webtoon ? 14 : 7, 'tout': t.tout, 'suivant': t.suivant, 'vite': t.vite, 'limite': t.limite,
    });
  }

  void basculer() {
    if (moteur == null) return;
    traduire(context, widget.serie);
    images.refaire();
    if (traduit && (moteur!.traducteurs.isEmpty)) unawaited(moteur!.charger());
  }

  Timer? _veille;
  /// Une demi-heure sans changer de page : le lecteur est oublié ouvert, le PC peut dormir.
  void _actif() {
    _veille?.cancel();
    _veille = Timer(const Duration(minutes: 30), () => _eveil(false));
    _eveil(confort.oui('eveil', true));
  }

  bool _eveille = false;
  void _eveil(bool oui) {
    if (oui == _eveille) return;
    _eveille = oui;
    unawaited(_fenetre('eveil', oui));
  }

  Future<void> _fenetre(String n, bool v) async {
    try {
      await fenetre.invokeMethod<void>(n, v);
    } on MissingPluginException catch (_) {}
  }

  @override
  void dispose() {
    cache?.cancel();
    _veille?.cancel();
    moteur?.change = null;
    moteur?.lire(null);
    _eveil(false);
    if (plein) unawaited(_fenetre('plein', false));
    unawaited(seance.fermer());
    images.dispose();
    seance.dispose();
    clavier.dispose();
    essai.dispose();
    super.dispose();
  }

  Future<void> ouvrir(int r, {bool fin = false}) async {
    final n = ++fois;
    setState(() {
      demande = r;
      erreur = null;
      if (ouvert?.rang != r) ouvert = null;
    });
    try {
      final o = await seance.ouvrir(r);
      if (!mounted || n != fois) return;
      setState(() {
        ouvert = o;
        seance.ouvert = o;
        seance.fin = seance.page = fin ? o.total - 1 : math.min(seance.depart(r), o.total - 1);
      });
    } catch (e) {
      if (mounted && n == fois) setState(() => erreur = e);
    }
  }

  void autre(int sens, {bool bouton = false}) {
    final v = seance.voisin(ouvert == null ? demande : seance.ouvert!.rang, sens);
    if (v == null) return setState(() => barres = true);
    unawaited(ouvrir(v, fin: sens < 0 && !bouton));
  }

  void fermer() => Navigator.of(context).pop();

  void bouge() {
    if (barres && !panneau && confort.oui('masquer', true)) setState(() => barres = false);
  }

  void toucher(Offset p) {
    final t = MediaQuery.sizeOf(context), m = mode;
    var z = zone(confort.zones(m), p.dx / t.width, p.dy / t.height);
    if (confort.oui('zonesInverses')) z = -z;
    if (z != 0) return vue?.pas(m.versGauche ? -z : z);
    setState(() => barres = !barres);
  }

  void ecran() {
    setState(() => plein = !plein);
    unawaited(_fenetre('plein', plein));
  }

  void defiler() {
    setState(() {
      auto = !auto;
      if (auto) barres = false;
    });
    vue?.defiler(auto);
  }

  void marquer() {
    final c = _frais(seance.ouvert);
    if (c != null) depot.marquer(widget.serie, c);
  }

  Chapitre? _frais(ChapitreOuvert? o) => o == null ? null : depot.serie(widget.serie.source, widget.serie.id)?.chapitres.where((c) => c.id == o.chapitre.id).firstOrNull;

  void _largeur(double l) => depot.regler('lecteur.largeur', l);

  void _souris([PointerEvent? _]) {
    cache?.cancel();
    if (!souris) setState(() => souris = true);
    cache = Timer(const Duration(seconds: 2), () {
      if (mounted && !barres) setState(() => souris = false);
    });
  }

  KeyEventResult touche(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final q = gesteDe(depot, true, e), g = mode.versGauche ? 1 : -1;
    if (q == null) return KeyEventResult.ignored;
    if (q.une && e is! KeyDownEvent) return KeyEventResult.handled;
    switch (q) {
      case Geste.gauche: vue?.pas(g);
      case Geste.droite: vue?.pas(-g);
      case Geste.descendre: vue?.glisser(1);
      case Geste.monter: vue?.glisser(-1);
      case Geste.avancer: vue?.pas(1);
      case Geste.reculer: vue?.pas(-1);
      case Geste.debut: vue?.bord(-1);
      case Geste.fin: vue?.bord(1);
      case Geste.chapitreApres: autre(1, bouton: true);
      case Geste.chapitreAvant: autre(-1, bouton: true);
      case Geste.agrandir: vue?.zoomer(1.15);
      case Geste.reduire: vue?.zoomer(1 / 1.15);
      case Geste.pleinEcran: ecran();
      case Geste.traduire: basculer();
      case Geste.marquer: marquer();
      case Geste.defiler: defiler();
      case Geste.barres: setState(() => barres = !barres);
      case Geste.reglages: reglages();
      case Geste.fermer: plein ? ecran() : fermer();
      case _: return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> reglages() async {
    setState(() => panneau = true);
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Fermer les réglages',
      barrierColor: const Color(0x00000000),
      transitionDuration: const Duration(milliseconds: 160),
      transitionBuilder: (_, a, _, c) => SlideTransition(position: Tween(begin: const Offset(.3, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)), child: FadeTransition(opacity: a, child: c)),
      pageBuilder: (c, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: SizedBox(
            width: 430,
            child: Verre(dense: true, hauteur: double.infinity, rayon: 20, child: _Panneau(serie: widget.serie, filtre: (n, v) => essai.value = (n, v), fermer: () => Navigator.pop(c))),
          ),
        ),
      ),
    );
    if (mounted) setState(() => panneau = false);
  }

  void chapitres(BuildContext c) {
    final l = widget.serie.chapitres, r = ouvert == null ? demande : seance.ouvert!.rang, debut = math.max(0, math.min(r - 6, l.length - 14));
    // les voisins du chapitre ouvert : la liste entière est sur la fiche
    menu(c, titre: widget.serie.titre, [for (var i = debut; i < math.min(l.length, debut + 14); i++) choix(l[i].titre, i == r ? null : () => ouvrir(i), icone: i == r ? CupertinoIcons.checkmark : l[i].surPC ? null : CupertinoIcons.cloud_download)]);
  }

  Object? _avantRogner;

  @override
  Widget build(BuildContext context) {
    Chez.de(context);
    final c = confort, o = ouvert, t = MediaQuery.sizeOf(context);
    if (!c.oui('eveil', true)) _eveil(false);
    if (o != null) mode = c.mode(widget.serie, o);
    _demander();
    final rogne = c.rogner && !mode.bande;
    if (_avantRogner != null && _avantRogner != rogne) images.refaire();
    _avantRogner = rogne;
    final deux = switch (c.disposition) { 'une' => false, 'deux' => true, _ => t.width > t.height };
    Widget? page;
    if (o != null) {
      // une clé nouvelle refait la vue à la page en cours
      final Key k = ValueKey(mode.bande ? (fois, mode, c.oui('infini', true), c.chaine) : (fois, mode, deux, c.chaine, c.oui('decale'), c.oui('couper'), c.oui('couperInverse')));
      if (k != _cleAvant) {
        _cleAvant = k;
        cle = GlobalKey();
        if (auto) WidgetsBinding.instance.addPostFrameCallback((_) => vue?.defiler(auto));
      }
      page = mode.bande
          ? VueBande(key: cle, seance: seance, images: images, confort: c, mode: mode, largeur: c.largeur, toucher: toucher, autreChapitre: autre, changerLargeur: _largeur, bouge: bouge)
          : VuePages(key: cle, seance: seance, images: images, confort: c, mode: mode, deux: deux, toucher: toucher, autreChapitre: autre, bouge: bouge);
    }
    return Focus(
      focusNode: clavier,
      autofocus: true,
      onKeyEvent: touche,
      child: Listener(
        onPointerDown: (e) {
          if (e.buttons & kBackMouseButton != 0) fermer();
          if (auto) defiler();
        },
        child: MouseRegion(
          cursor: souris || barres ? MouseCursor.defer : SystemMouseCursors.none,
          onHover: _souris,
          child: ColoredBox(
            color: couleurFond(context, c.fond),
            child: Stack(children: [
              Positioned.fill(
                child: page == null
                    ? _attente()
                    : ValueListenableBuilder(
                        valueListenable: essai,
                        builder: (_, e, w) {
                          final f = filtres(sombre: e?.$1 == 'sombre' ? e!.$2 : c.sombre, chaud: e?.$1 == 'chaud' ? e!.$2 : c.chaud, gris: c.oui('gris'), inverse: c.oui('inverse'));
                          return f == null ? w! : ColorFiltered(colorFilter: ColorFilter.matrix(f), child: w);
                        },
                        child: page,
                      ),
              ),
              ListenableBuilder(listenable: seance, builder: (c, _) => _barres(c)),
              if (moteur != null && traduit)
                Positioned(
                  left: 16, right: 16, bottom: barres ? 80 : 16,
                  child: ListenableBuilder(
                    listenable: Listenable.merge([seance, moteur]),
                    builder: (_, _) => Center(child: o == null ? null : SuiviTraduction(moteur!, seance.ouvert!.chapitre.id, seance.ouvert!.total, seance.page + 1, tout: barres)),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Key? _cleAvant;

  Widget _attente() {
    final c = widget.serie.chapitres[demande];
    if (erreur == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CupertinoActivityIndicator(color: CupertinoColors.systemGrey),
          if (!c.surPC) const Padding(padding: EdgeInsets.only(top: 12), child: Text('Téléchargement depuis iCloud…', style: TextStyle(color: CupertinoColors.systemGrey))),
        ]),
      );
    }
    final e = erreur;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('${c.titre} ne s’ouvre pas', style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 18, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(e is FormatException ? e.message : 'Le fichier n’a pas pu être lu.', style: const TextStyle(color: CupertinoColors.systemGrey)),
        CupertinoButton(onPressed: () => ouvrir(demande), child: Text('Réessayer', style: TextStyle(color: context.accent))),
      ]),
    );
  }

  Widget _barres(BuildContext context) {
    final o = seance.ouvert, c = _frais(o), total = ouvert == null ? 0 : o!.total, page = seance.page + 1;
    final verticale = mode.bande && !mode.couche && confort.oui('verticale', true);
    Widget cachee(Widget w, Offset vers) => IgnorePointer(
          ignoring: !barres,
          child: AnimatedSlide(offset: barres ? Offset.zero : vers, duration: const Duration(milliseconds: 180), curve: Curves.easeOut, child: AnimatedOpacity(opacity: barres ? 1 : 0, duration: const Duration(milliseconds: 180), child: w)),
        );
    return Stack(children: [
      Positioned(
        left: 16, right: 16, top: 14,
        child: cachee(
            Row(children: [
              Verre(dense: true, child: Rond(CupertinoIcons.chevron_back, 'Fermer', (_) => fermer())),
              const SizedBox(width: 12),
              Expanded(
                child: Center(
                  child: Verre(
                dense: true,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text(widget.serie.chapitres[ouvert == null ? demande : o!.rang].titre, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                      Text(widget.serie.titre, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: context.gris)),
                    ]),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Verre(
                dense: true,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Rond(CupertinoIcons.list_bullet, 'Chapitres', chapitres),
                  Rond(plein ? CupertinoIcons.fullscreen_exit : CupertinoIcons.fullscreen, plein ? 'Quitter le plein écran' : 'Plein écran', (_) => ecran()),
                ]),
              ),
            ]),
            const Offset(0, -1.5)),
      ),
      Positioned(
        left: 16, right: 16, bottom: 16,
        child: cachee(
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: Verre(
                dense: true,
                  hauteur: 52,
                  rayon: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(children: [
                    Rond(c?.marque ?? false ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark, 'Marque-page', (_) => marquer(), couleur: c?.marque ?? false ? context.accent : null),
                    Rond(CupertinoIcons.backward_end, 'Chapitre précédent', (_) => autre(-1, bouton: true)),
                    Expanded(
                      child: total == 0
                          ? const SizedBox()
                          : verticale
                              ? Center(child: Text('$page sur $total', style: const TextStyle(fontSize: 14)))
                              : Avancement(page: page, total: total, inverse: mode.versGauche, vif: mode.bande, aller: (n) => vue?.allerA(n - 1)),
                    ),
                    Rond(CupertinoIcons.forward_end, 'Chapitre suivant', (_) => autre(1, bouton: true)),
                    if (moteur != null)
                      Rond(traduit ? CupertinoIcons.captions_bubble_fill : CupertinoIcons.captions_bubble, traduit ? 'Voir l’original' : 'Traduire en français', (_) => basculer(),
                          long: (c) => menuTraducteur(c, moteur!, serie: widget.serie.titre, refaire: traduit && o != null ? () => moteur!.refaire(seance.ouvert!.chapitre.id, seance.page + 1) : null, reglages: reglages), couleur: traduit ? context.accent : null),
                    Rond(CupertinoIcons.play_circle, 'Défilement automatique', (_) => defiler()),
                    Rond(CupertinoIcons.gear, 'Réglages de lecture', (_) => reglages()),
                  ]),
                ),
              ),
            ),
            const Offset(0, 1.5)),
      ),
      if (verticale && total > 1)
        Positioned(
          right: 16, top: 84, bottom: 90, width: 44,
          child: cachee(Verre(dense: true, hauteur: null, child: Avancement(page: page, total: total, vertical: true, vif: true, aller: (n) => vue?.allerA(n - 1))), const Offset(1.5, 0)),
        ),
    ]);
  }
}

/// Barre d'avancement. `vif` : la page suit la main, sinon elle change quand on lâche.
class Avancement extends StatefulWidget {
  const Avancement({super.key, required this.page, required this.total, required this.aller, this.vertical = false, this.inverse = false, this.vif = false});
  final int page, total;
  final bool vertical, inverse, vif;
  final void Function(int) aller;
  @override
  State<Avancement> createState() => _Avancement();
}

class _Avancement extends State<Avancement> {
  int? en;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final v = widget.vertical, long = (v ? c.maxHeight : c.maxWidth) - 32, p = en ?? widget.page;
        final part = widget.total < 2 ? 1.0 : (p - 1) / (widget.total - 1);
        void suivre(Offset o) {
          final x = (((v ? o.dy : o.dx) - 16) / math.max(1, long)).clamp(0.0, 1.0), n = 1 + ((widget.inverse ? 1 - x : x) * (widget.total - 1)).round();
          if (n == en) return;
          setState(() => en = n);
          if (widget.vif) widget.aller(n);
        }

        void lacher() {
          final n = en;
          setState(() => en = null);
          if (n != null && !widget.vif) widget.aller(n);
        }

        final ou = 16 + long * (widget.inverse ? 1 - part : part);
        Widget trait(double debut, double fin, Color couleur) => Positioned(
              left: v ? c.maxWidth / 2 - 2 : debut, top: v ? debut : 29, width: v ? 4 : math.max(0, fin - debut), height: v ? math.max(0, fin - debut) : 4,
              child: DecoratedBox(decoration: BoxDecoration(color: couleur, borderRadius: BorderRadius.circular(2))),
            );
        return Semantics(
          slider: true,
          label: 'Page',
          value: '$p sur ${widget.total}',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => suivre(d.localPosition),
            onTapUp: (_) => lacher(),
            onPanStart: (d) => suivre(d.localPosition),
            onPanUpdate: (d) => suivre(d.localPosition),
            onPanEnd: (_) => lacher(),
            onPanCancel: lacher,
            child: Stack(children: [
              trait(16, 16 + long, const Color(0x80808080)),
              widget.inverse ? trait(ou, 16 + long, context.accent) : trait(16, ou, context.accent),
              Positioned(
                left: v ? c.maxWidth / 2 - 9 : ou - 9, top: v ? ou - 9 : 22, width: 18, height: 18,
                child: const DecoratedBox(decoration: BoxDecoration(color: CupertinoColors.white, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x59000000), blurRadius: 3, offset: Offset(0, 1))])),
              ),
              if (!v) Positioned(left: 0, right: 0, top: 4, child: Text('$p sur ${widget.total}', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: context.gris))),
            ]),
          ),
        );
      });
}

class _Panneau extends StatefulWidget {
  const _Panneau({required this.serie, required this.filtre, required this.fermer});
  final Serie serie;
  final void Function(String, double) filtre;
  final VoidCallback fermer;
  @override
  State<_Panneau> createState() => _PanneauState();
}

class _PanneauState extends State<_Panneau> {
  final defile = ScrollController();
  @override
  void dispose() {
    defile.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
          child: Row(children: [const Expanded(child: Text('Réglages de lecture', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))), Rond(CupertinoIcons.xmark, 'Fermer', (_) => widget.fermer())]),
        ),
        Expanded(
          child: Molette(
            controller: defile,
            child: SingleChildScrollView(controller: defile, physics: const SansAttente(), padding: const EdgeInsets.fromLTRB(14, 10, 14, 10), child: Column(children: [ReglagesLecture(serie: widget.serie, filtre: widget.filtre), if (Chez.moteur(context) != null) const ReglagesTraduction()])),
          ),
        ),
      ]);
}
