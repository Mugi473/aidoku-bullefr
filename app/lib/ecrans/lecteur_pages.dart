// Lecture page par page : mangas et comics, une ou deux pages, avec agrandissement.
import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../coeur/mise_en_page.dart';
import '../coeur/seance.dart';
import 'allure.dart';
import 'lecteur_vue.dart';

class VuePages extends StatefulWidget {
  const VuePages({super.key, required this.seance, required this.images, required this.confort, required this.mode, required this.deux, required this.toucher, required this.autreChapitre, required this.bouge});
  final Seance seance;
  final Images images;
  final Confort confort;
  final Mode mode;
  final bool deux;
  final void Function(Offset) toucher;
  final void Function(int sens) autreChapitre;
  final VoidCallback bouge;
  @override
  State<VuePages> createState() => VuePagesState();
}

class VuePagesState extends State<VuePages> with SingleTickerProviderStateMixin implements VueLecteur {
  late final o = widget.seance.ouvert!;
  late final plan = planches(o.tailles,
      deux: widget.deux, decale: widget.confort.oui('decale'), couper: widget.confort.oui('couper'), inverse: widget.confort.oui('couperInverse'), versGauche: widget.mode.versGauche);
  late final chaine = widget.confort.chaine;
  late final tete = !chaine && widget.seance.voisin(o.rang, -1) != null, queue = !chaine || widget.seance.voisin(o.rang, 1) == null;
  late int cible = math.max(0, plan.indexWhere((p) => p.any((m) => m.page == widget.seance.page))) + (tete ? 1 : 0);
  late final pages = PageController(initialPage: cible);
  late final grossir = AnimationController(vsync: this, duration: const Duration(milliseconds: 180))..addListener(_anime);
  Size taille = Size.zero;
  double dpr = 1;
  double z = 1;
  Offset coin = Offset.zero;
  (double, Offset, double, Offset)? trajet;
  ChapitreOuvert? suivant;
  Timer? nette, minuterie;

  int get nombre => plan.length + (tete ? 1 : 0) + (queue ? 1 : 0);
  Planche? a(int i) => i - (tete ? 1 : 0) >= 0 && i - (tete ? 1 : 0) < plan.length ? plan[i - (tete ? 1 : 0)] : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _arrive();
    });
  }

  @override
  void dispose() {
    nette?.cancel();
    minuterie?.cancel();
    grossir.dispose();
    pages.dispose();
    super.dispose();
  }

  void _arrive() {
    final p = a(cible);
    if (p != null) widget.seance.vu(o, p.map((m) => m.page).reduce(math.min), p.map((m) => m.page).reduce(math.max));
    demander();
    final v = widget.seance.voisin(o.rang, 1);
    if (suivant == null && v != null && cible >= nombre - 5 && widget.seance.chapitres[v].surPC) {
      unawaited(widget.seance.ouvrir(v).then((x) {
        suivant = x;
        if (mounted) demander();
      }, onError: (_) {}));
    }
  }

  double _proportion(ChapitreOuvert c, Morceau m) => c.tailles[m.page].$1 / c.tailles[m.page].$2 / (m.part == Part.entiere ? 1 : 2);

  /// Hauteur commune aux pages d'une planche.
  double _hauteur(Size t, Iterable<double> proportions) => math.min(t.height, t.width / proportions.fold(0.0, (s, p) => s + p));

  void demander() {
    if (taille.isEmpty) return;
    final l = <(ClePage, int)>[], deja = <ClePage>{};
    void page(ChapitreOuvert c, Planche p, double zoom) {
      final h = _hauteur(taille, p.map((m) => _proportion(c, m)));
      for (final m in p) {
        final t = c.tailles[m.page];
        // des bordures rognées agrandissent le reste
        if (deja.add((c.rang, m.page))) l.add(((c.rang, m.page), largeurUtile(h * t.$1 / t.$2 * dpr * zoom * (widget.confort.rogner ? 1.15 : 1), t.$1)));
      }
    }

    for (var i = cible; i <= cible + widget.confort.avance; i++) {
      final p = a(i);
      if (p != null) page(o, p, i == cible ? z : 1);
    }
    if (a(cible - 1) case final p?) page(o, p, 1);
    final s = suivant;
    if (s != null) {
      for (var i = 0; i < math.min(2, s.total); i++) {
        page(s, [(page: i, part: Part.entiere)], 1);
      }
    }
    widget.images.vouloir(l);
  }

  @override
  void pas(int sens) {
    final n = cible + sens;
    if (n < 0 || n >= nombre) return widget.autreChapitre(sens);
    _vers(n, widget.confort.oui('anime', true));
  }

  void _vers(int n, bool anime) {
    setState(() {
      cible = n;
      z = 1;
      coin = Offset.zero;
    });
    if (anime) {
      pages.animateToPage(n, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    } else {
      pages.jumpToPage(n);
    }
    widget.bouge();
    _arrive();
  }

  @override
  void glisser(int sens) => z > 1 ? _placer(z, coin - Offset(0, sens * taille.height * .2)) : pas(sens);
  @override
  void allerA(int page) => _vers(math.max(0, plan.indexWhere((p) => p.any((m) => m.page == page))) + (tete ? 1 : 0), false);
  @override
  void bord(int sens) => allerA(sens < 0 ? 0 : o.total - 1);
  @override
  void zoomer(double f) => _zoom(f, taille.center(Offset.zero));
  @override
  void defiler(bool oui) {
    minuterie?.cancel();
    if (oui) minuterie = Timer.periodic(Duration(seconds: widget.confort.secondes), (_) => pas(1));
  }

  void _placer(double zoom, Offset c) {
    final n = zoom.clamp(1.0, 6.0);
    setState(() {
      z = n;
      coin = Offset(c.dx.clamp(taille.width * (1 - n), 0.0), c.dy.clamp(taille.height * (1 - n), 0.0));
    });
    // agrandie, la page est relue avec plus de détails
    nette?.cancel();
    nette = Timer(const Duration(milliseconds: 220), demander);
  }

  void _zoom(double f, Offset ou) {
    final n = (z * f).clamp(1.0, 6.0);
    _placer(n, ou - (ou - coin) * (n / z));
  }

  void _anime() {
    final (z0, c0, z1, c1) = trajet!;
    final t = Curves.easeOut.transform(grossir.value);
    _placer(z0 + (z1 - z0) * t, Offset.lerp(c0, c1, t)!);
  }

  void _double(TapDownDetails d) {
    trajet = z > 1 ? (z, coin, 1, Offset.zero) : (1, Offset.zero, 2.2, d.localPosition * (1 - 2.2));
    grossir.forward(from: 0);
  }

  double _cran = 0;
  DateTime _dernier = DateTime(2000);
  void _molette(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    if (HardwareKeyboard.instance.isControlPressed) return _zoom(math.exp(-e.scrollDelta.dy / 400), e.localPosition);
    if (z > 1) return _placer(z, coin - e.scrollDelta * vitesseMolette(context));
    // un cran de molette tourne une page ; un pavé tactile envoie beaucoup de petits mouvements
    final n = DateTime.now();
    if (n.difference(_dernier).inMilliseconds > 250) _cran = 0;
    _cran += e.scrollDelta.dy + e.scrollDelta.dx;
    if (_cran.abs() >= 60 && n.difference(_dernier).inMilliseconds > 90) {
      pas(_cran.sign.toInt());
      _cran = 0;
      _dernier = n;
    }
  }

  double _pince = 1;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final t = c.biggest, r = MediaQuery.devicePixelRatioOf(context);
        if (t != taille || r != dpr) {
          taille = t;
          dpr = r;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) demander();
          });
        }
        return Listener(
          onPointerSignal: _molette,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => widget.toucher(d.globalPosition),
            onDoubleTapDown: widget.confort.oui('sansDouble') ? null : _double,
            onDoubleTap: widget.confort.oui('sansDouble') ? null : () {},
            onScaleStart: (_) => _pince = 1,
            onScaleUpdate: (d) {
              if (d.scale != 1) _zoom(d.scale / _pince, d.localFocalPoint);
              _pince = d.scale;
              if (z > 1) _placer(z, coin + d.focalPointDelta);
            },
            onScaleEnd: (d) {
              final v = d.velocity.pixelsPerSecond, x = widget.mode == Mode.vertical ? v.dy : widget.mode.versGauche ? -v.dx : v.dx;
              if (z == 1 && x.abs() > 300) pas(x < 0 ? 1 : -1);
            },
            child: ClipRect(
              child: Transform(
                transform: Matrix4.translationValues(coin.dx, coin.dy, 0)..scaleByDouble(z, z, 1, 1),
                child: PageView.builder(
                  controller: pages,
                  physics: const NeverScrollableScrollPhysics(),
                  reverse: widget.mode.versGauche,
                  scrollDirection: widget.mode == Mode.vertical ? Axis.vertical : Axis.horizontal,
                  itemCount: nombre,
                  itemBuilder: (_, i) {
                    final p = a(i);
                    return p == null ? Annonce(widget.seance, o.rang, i == 0 && tete ? -1 : 1, widget.autreChapitre) : _planche(p);
                  },
                ),
              ),
            ),
          ),
        );
      });

  Widget _planche(Planche p) => ListenableBuilder(
        listenable: widget.images,
        builder: (_, _) {
          double proportion(Morceau m) {
            final c = widget.images[(o.rang, m.page)]?.cadre;
            return _proportion(o, m) * (c == null ? 1 : c.width / c.height);
          }

          final h = _hauteur(taille, p.map(proportion)), l = [for (final m in p) SizedBox(width: h * proportion(m), height: h, child: DessinPage(widget.images, (o.rang, m.page), part: m.part))];
          return Center(child: Row(mainAxisSize: MainAxisSize.min, textDirection: TextDirection.ltr, children: widget.mode.versGauche ? l.reversed.toList() : l));
        },
      );
}
