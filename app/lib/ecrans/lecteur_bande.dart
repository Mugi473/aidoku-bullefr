// Lecture en bande : webtoons, et pages à la suite. Les chapitres voisins s'ajoutent au bout.
import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/scheduler.dart';

import '../coeur/mise_en_page.dart';
import '../coeur/seance.dart';
import 'allure.dart';
import 'lecteur_vue.dart';

class VueBande extends StatefulWidget {
  const VueBande({super.key, required this.seance, required this.images, required this.confort, required this.mode, required this.largeur, required this.toucher, required this.autreChapitre, required this.changerLargeur, required this.bouge});
  final Seance seance;
  final Images images;
  final Confort confort;
  final Mode mode;
  final double largeur;
  final void Function(Offset) toucher;
  final void Function(int sens) autreChapitre;
  final void Function(double) changerLargeur;
  final VoidCallback bouge;
  @override
  State<VueBande> createState() => VueBandeState();
}

/// Une page, ou l'annonce qui suit un chapitre (`page` vaut alors son nombre de pages).
typedef Bout = ({ChapitreOuvert c, int page});

class VueBandeState extends State<VueBande> with SingleTickerProviderStateMixin implements VueLecteur {
  late List<ChapitreOuvert> chapitres = [widget.seance.ouvert!];
  late final ScrollController defile;
  final molette = GlobalKey<MoletteState>();
  late final Ticker horloge = createTicker(_auto);
  Duration avant = Duration.zero;
  List<Bout> bouts = [];
  List<double> debuts = [0];
  Size taille = Size.zero;
  double largeur = 0, dpr = 1;
  bool pret = false, cherche = false;

  bool get couche => widget.mode.couche;
  double get ecran => couche ? taille.width : taille.height;
  bool get infini => widget.confort.oui('infini', true);

  @override
  void dispose() {
    horloge.dispose();
    if (pret) defile.dispose();
    super.dispose();
  }

  void _calculer() {
    bouts = [
      for (final c in chapitres) ...[
        for (var i = 0; i < c.total; i++) (c: c, page: i),
        if (!widget.confort.chaine || c == chapitres.last) (c: c, page: c.total),
      ],
    ];
    final ecart = widget.mode == Mode.webtoon ? 0.0 : 14.0;
    debuts = [0];
    for (final b in bouts) {
      final double e;
      if (b.page == b.c.total) {
        e = b.c == chapitres.last ? math.max(260, ecran * .5) : 200;
      } else {
        final t = b.c.tailles[b.page];
        e = (couche ? taille.height * t.$1 / t.$2 : largeur * t.$2 / t.$1) + ecart;
      }
      debuts.add(debuts.last + e);
    }
  }

  int _a(double p) {
    var g = 0, d = bouts.length - 1;
    while (g < d) {
      final m = (g + d + 1) ~/ 2;
      debuts[m] <= p ? g = m : d = m - 1;
    }
    return g;
  }

  int _rang(ChapitreOuvert c, int page) => bouts.indexWhere((b) => b.c == c && b.page == page);

  void _mesurer(Size t, double r) {
    final l = math.min(widget.largeur, t.width);
    if (t == taille && l == largeur && r == dpr) return;
    // le milieu de l'écran reste au même endroit du dessin
    int i = 0;
    double reste = 0;
    if (pret && defile.hasClients) {
      final m = defile.position.pixels + ecran / 2;
      i = _a(m);
      reste = (m - debuts[i]) / (debuts[i + 1] - debuts[i]);
    }
    taille = t;
    largeur = l;
    dpr = r;
    _calculer();
    if (!pret) {
      pret = true;
      defile = ScrollController(initialScrollOffset: debuts[_rang(widget.seance.ouvert!, widget.seance.page)])..addListener(_suivre);
    } else if (defile.hasClients) {
      final p = debuts[i] + reste * (debuts[i + 1] - debuts[i]) - ecran / 2;
      molette.currentState?.decaler(p - defile.position.pixels);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _suivre();
      demander();
    });
  }

  int _demande = -1;
  void _suivre() {
    if (!defile.hasClients) return;
    final p = defile.position.pixels, b = bouts[_a(p + ecran * .4)], c = b.c, n = c.total;
    final fin = debuts[_rang(c, n - 1) + 1];
    final page = math.min(b.page, n - 1);
    widget.seance.vu(c, page, p + ecran >= fin - 2 ? n - 1 : page);
    final i = _a(p);
    if (i != _demande) {
      _demande = i;
      demander();
    }
    if (!infini || cherche) return;
    if (debuts.last - p < ecran * 6) _ajouter(1);
    if (p < ecran * 2) _ajouter(-1);
  }

  Future<void> _ajouter(int sens) async {
    final v = widget.seance.voisin(sens > 0 ? chapitres.last.rang : chapitres.first.rang, sens);
    // un chapitre encore dans iCloud n'est téléchargé que si on le demande
    if (v == null || !widget.seance.chapitres[v].surPC || _rates.contains(v)) return;
    cherche = true;
    try {
      final c = await widget.seance.ouvrir(v);
      if (!mounted) return;
      final total = debuts.last;
      setState(() {
        chapitres = sens > 0 ? [...chapitres, c] : [c, ...chapitres];
        _calculer();
        _demande = -1;
      });
      if (sens < 0) molette.currentState?.decaler(debuts.last - total);
    } catch (_) {
      _rates.add(v);
    } finally {
      cherche = false;
    }
  }

  final _rates = <int>{};

  void demander() {
    if (!pret || !defile.hasClients) return;
    final p = defile.position.pixels, i = _a(p), l = <(ClePage, int)>[];
    void page(int n) {
      if (n < 0 || n >= bouts.length || bouts[n].page == bouts[n].c.total) return;
      final b = bouts[n], t = b.c.tailles[b.page];
      l.add(((b.c.rang, b.page), largeurUtile((couche ? taille.height * t.$1 / t.$2 : largeur) * dpr, t.$1)));
    }

    // de petites pages : il en faut plus pour remplir l'écran
    var n = i, apres = 0;
    for (; n < bouts.length && (debuts[n] < p + ecran || apres < widget.confort.avance || debuts[n] < p + ecran * 2.5); n++) {
      if (debuts[n] >= p + ecran) apres++;
      page(n);
    }
    page(i - 1);
    page(i - 2);
    widget.images.vouloir(l);
  }

  void _pousser(double d) {
    widget.bouge();
    molette.currentState?.pousser(d);
  }

  @override
  void pas(int sens) => _pousser(sens * ecran * .85);
  @override
  void glisser(int sens) => _pousser(sens * 160);
  @override
  void allerA(int page) {
    molette.currentState?.arreter();
    defile.jumpTo(math.min(debuts[_rang(widget.seance.ouvert!, page)], defile.position.maxScrollExtent));
  }

  @override
  void bord(int sens) => allerA(sens < 0 ? 0 : widget.seance.ouvert!.total - 1);
  @override
  void zoomer(double f) => widget.changerLargeur((largeur * f).clamp(300.0, math.max(300.0, taille.width)));
  @override
  void defiler(bool oui) {
    horloge.stop();
    avant = Duration.zero;
    if (oui) horloge.start();
  }

  void _auto(Duration t) {
    final dt = (t - avant).inMicroseconds / 1e6;
    avant = t;
    if (defile.hasClients) defile.jumpTo(math.min(defile.position.pixels + widget.confort.vitesse * 22 * dt, defile.position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        _mesurer(c.biggest, MediaQuery.devicePixelRatioOf(context));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => widget.toucher(d.globalPosition),
          child: Molette(
            key: molette,
            controller: defile,
            barre: false,
            axe: couche ? Axis.horizontal : Axis.vertical,
            inverse: widget.mode.versGauche,
            zoom: (d) => zoomer(math.exp(-d / 600)),
            bouge: widget.bouge,
            child: ListView.builder(
              controller: defile,
              physics: const SansAttente(),
              padding: EdgeInsets.zero,
              scrollDirection: couche ? Axis.horizontal : Axis.vertical,
              reverse: widget.mode.versGauche,
              itemCount: bouts.length,
              itemExtentBuilder: (i, _) => i < bouts.length ? debuts[i + 1] - debuts[i] : null,
              itemBuilder: (_, i) {
                final b = bouts[i];
                if (b.page == b.c.total) return Annonce(widget.seance, b.c.rang, 1, widget.autreChapitre, bouton: b.c == chapitres.last);
                final page = DessinPage(widget.images, (b.c.rang, b.page));
                if (couche) return Padding(padding: const EdgeInsets.only(right: 14), child: page);
                return Center(child: Padding(padding: EdgeInsets.only(bottom: widget.mode == Mode.webtoon ? 0 : 14), child: SizedBox(width: largeur, child: page)));
              },
            ),
          ),
        );
      });
}
