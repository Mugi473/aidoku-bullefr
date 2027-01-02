// Ce que partagent les deux façons de lire : réglages, images décodées, dessin d'une page et annonce entre deux chapitres.
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/cbz.dart';
import '../coeur/depot.dart';
import '../coeur/mise_en_page.dart';
import '../coeur/seance.dart';
import '../coeur/tampon.dart';
import 'allure.dart';

typedef ClePage = (int rang, int page);

class ImagePage {
  const ImagePage(this.image, this.cadre);
  final ui.Image image;
  /// Partie utile, de 0 à 1.
  final Rect cadre;
}

typedef Images = Tampon<ClePage, ImagePage>;

/// Réglages de lecture, avec les valeurs de départ de l'iPad.
class Confort {
  const Confort(this.d);
  final Depot d;
  bool oui(String n, [bool defaut = false]) => d.reglage('lecteur.$n', defaut);
  String get disposition => d.reglage('lecteur.disposition', 'auto');
  int get avance => d.reglage('lecteur.avance', 4);
  double get largeur => d.reglage('lecteur.largeur', 800.0);
  int get vitesse => d.reglage('lecteur.vitesse', 5);
  int get secondes => d.reglage('lecteur.secondes', 10);
  double get sombre => d.reglage('lecteur.sombre', 0.0);
  double get chaud => d.reglage('lecteur.chaud', 0.0);
  String get fond => d.reglage('lecteur.fond', 'noir');
  bool get rogner => oui('rogner');
  bool get chaine => oui('chaine');

  static String cleMode(Serie s) => 'lecteur.mode.${s.source}.${s.id}';
  Mode mode(Serie s, ChapitreOuvert o) => Mode.de(d.reglage(cleMode(s), '')) ?? Mode.de(d.reglage('lecteur.mode', '')) ?? modeAuto(o.tailles, s.entree?.sens ?? 0);

  /// Un webtoon se clique en haut et en bas, une page à gauche et à droite.
  String zones(Mode m) {
    var z = d.reglage('lecteur.zones', 'disabled');
    if (m.bande) {
      final w = d.reglage('lecteur.zonesWebtoon', '=');
      if (w != '=') z = w;
    }
    return z != 'auto' ? z : m.bande && !m.couche ? 'l-shaped' : 'left-right';
  }
}

const fonds = {'noir': 'Noir', 'gris': 'Gris foncé', 'blanc': 'Blanc', 'app': 'Comme l’app'};
Color couleurFond(BuildContext c, String nom) => switch (nom) { 'gris' => const Color(0xFF1C1C1F), 'blanc' => const Color(0xFFFFFFFF), 'app' => c.fond, _ => const Color(0xFF000000) };

Future<Uint8List> _octets(String chemin, PageCbz p) => Isolate.run(() => lirePage(chemin, p));

/// Décode à la taille montrée : une planche de 3000 pixels prendrait sinon six fois plus de mémoire.
Future<ImagePage> chargerPage(String chemin, PageCbz p, int largeur, {bool rogner = false}) async {
  final b = await ui.ImmutableBuffer.fromUint8List(await _octets(chemin, p)), d = await ui.ImageDescriptor.encoded(b);
  Future<ui.Image> image(int l) async {
    final c = await d.instantiateCodec(targetWidth: l < d.width ? l : null);
    try {
      return (await c.getNextFrame()).image;
    } finally {
      c.dispose();
    }
  }

  try {
    var cadre = const Rect.fromLTRB(0, 0, 1, 1);
    if (rogner) {
      final i = await image(300), o = await i.toByteData();
      if (o != null) {
        final (g, h, r, v) = cadreUtile(o.buffer.asUint8List(), i.width, i.height);
        cadre = Rect.fromLTRB(g, h, r, v);
      }
      i.dispose();
    }
    return ImagePage(await image(largeur), cadre);
  } finally {
    d.dispose();
    b.dispose();
  }
}

/// Largeur à décoder : arrondie, pour ne pas tout refaire à chaque pixel quand la fenêtre change de taille.
int largeurUtile(double voulue, int native) {
  final l = (voulue / 64).ceil() * 64;
  return l < 64 ? 64 : l < native ? l : native;
}

/// Ce que les boutons et le clavier demandent à la façon de lire en cours.
abstract class VueLecteur {
  /// Une page, ou presque un écran.
  void pas(int sens);
  /// Flèche haut ou bas.
  void glisser(int sens);
  void allerA(int page);
  void bord(int sens);
  void zoomer(double facteur);
  void defiler(bool oui);
}

class DessinPage extends StatelessWidget {
  const DessinPage(this.images, this.cle, {super.key, this.part = Part.entiere});
  final Images images;
  final ClePage cle;
  final Part part;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: images,
        builder: (context, _) {
          final i = images[cle];
          if (i != null) return _Morceau(i, part);
          if (images.erreur(cle) == null) return const Center(child: CupertinoActivityIndicator(color: CupertinoColors.systemGrey));
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Cette page est illisible', style: TextStyle(color: CupertinoColors.systemGrey)),
              CupertinoButton(onPressed: () => images.reessayer(cle), child: Text('Réessayer', style: TextStyle(color: context.accent))),
            ]),
          );
        },
      );
}

/// Une page, ou le morceau utile d'une page.
class _Morceau extends StatelessWidget {
  const _Morceau(this.i, this.part);
  final ImagePage i;
  final Part part;
  @override
  Widget build(BuildContext context) {
    final image = RawImage(image: i.image, fit: BoxFit.fill, width: double.infinity, height: double.infinity, filterQuality: FilterQuality.medium);
    var s = i.cadre;
    if (part == Part.gauche) s = Rect.fromLTRB(s.left, s.top, s.center.dx, s.bottom);
    if (part == Part.droite) s = Rect.fromLTRB(s.center.dx, s.top, s.right, s.bottom);
    if (s == const Rect.fromLTRB(0, 0, 1, 1)) return image;
    return LayoutBuilder(builder: (_, c) {
      final l = c.maxWidth / s.width, h = c.maxHeight / s.height;
      return Stack(clipBehavior: Clip.hardEdge, children: [Positioned(left: -s.left * l, top: -s.top * h, width: l, height: h, child: image)]);
    });
  }
}

/// Entre deux chapitres.
class Annonce extends StatelessWidget {
  const Annonce(this.seance, this.rang, this.sens, this.aller, {super.key, this.bouton = true});
  final Seance seance;
  final int rang, sens;
  final void Function(int) aller;
  final bool bouton;
  @override
  Widget build(BuildContext context) {
    final v = seance.voisin(rang, sens), c = v == null ? null : seance.chapitres[v];
    const gris = TextStyle(color: CupertinoColors.systemGrey, fontSize: 15);
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('${sens > 0 ? 'Fin' : 'Début'} : ${seance.chapitres[rang].titre}', style: gris),
        const SizedBox(height: 6),
        if (c == null)
          Text(sens > 0 ? 'C’est le dernier chapitre.' : 'C’est le premier chapitre.', style: gris)
        else ...[
          Text('${sens > 0 ? 'Suivant' : 'Précédent'} : ${c.titre}', style: gris.copyWith(fontSize: 18, fontWeight: FontWeight.w600)),
          if (!c.surPC) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Encore dans iCloud : l’ouvrir le télécharge.', style: gris)),
          if (bouton)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: CupertinoButton(color: context.accent, borderRadius: BorderRadius.circular(22), onPressed: () => aller(sens), child: Text(sens > 0 ? 'Chapitre suivant' : 'Chapitre précédent', style: const TextStyle(color: CupertinoColors.white))),
            ),
        ],
      ]),
    );
  }
}
