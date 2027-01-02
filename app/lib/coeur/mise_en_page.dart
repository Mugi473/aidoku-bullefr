// Règles du lecteur, sans écran : format d'une série, doubles pages, zones à cliquer, filtres et bordures.
import 'dart:math';
import 'dart:typed_data';

enum Mode {
  manga('rtl', 'Manga (droite à gauche)'),
  comics('ltr', 'Comics (gauche à droite)'),
  vertical('vertical', 'Vertical'),
  webtoon('webtoon', 'Webtoon'),
  continu('continuous', 'En continu, avec espaces'),
  horizontal('horizontal-ltr', 'Horizontal en continu (gauche à droite)'),
  horizontalGauche('horizontal-rtl', 'Horizontal en continu (droite à gauche)');

  const Mode(this.code, this.nom);
  final String code, nom;
  bool get bande => index >= webtoon.index;
  bool get couche => this == horizontal || this == horizontalGauche;
  bool get versGauche => this == manga || this == horizontalGauche;
  static Mode? de(String code) => values.where((m) => m.code == code).firstOrNull;
}

/// `sens` : ce que dit la source (1 manga, 2 comics, 3 vertical, 4 webtoon). Sinon, des pages très hautes font un webtoon.
Mode modeAuto(List<(int, int)> tailles, int sens) {
  if (sens == 4) return Mode.webtoon;
  if (tailles.isNotEmpty && tailles.fold(0.0, (s, t) => s + t.$2 / t.$1) / tailles.length > 2) return Mode.webtoon;
  return switch (sens) { 2 => Mode.comics, 3 => Mode.vertical, _ => Mode.manga };
}

enum Part { entiere, gauche, droite }

typedef Morceau = ({int page, Part part});
typedef Planche = List<Morceau>;

bool estLarge((int, int) t) => t.$1 > t.$2 * 1.1;

/// Ce qui est montré ensemble, dans l'ordre de lecture.
List<Planche> planches(List<(int, int)> tailles, {bool deux = false, bool decale = false, bool couper = false, bool inverse = false, bool versGauche = false}) {
  final r = <Planche>[];
  Planche? ouverte;
  for (final (i, t) in tailles.indexed) {
    final Morceau m = (page: i, part: Part.entiere);
    if (estLarge(t)) {
      ouverte = null;
      if (couper) {
        final parts = versGauche != inverse ? [Part.droite, Part.gauche] : [Part.gauche, Part.droite];
        r.addAll([for (final p in parts) [(page: i, part: p)]]);
      } else {
        r.add([m]);
      }
    } else if (ouverte != null) {
      ouverte.add(m);
      ouverte = null;
    } else {
      r.add([m]);
      if (deux && !(decale && i == 0)) ouverte = r.last;
    }
  }
  return r;
}

const zones = {'disabled': 'Désactivées', 'auto': 'Automatique', 'left-right': 'Gauche et droite', 'l-shaped': 'En forme de L', 'kindle': 'Kindle', 'edge': 'Bords'};

/// -1 : côté gauche, 1 : côté droit, 0 : les barres. `x` et `y` vont de 0 à 1.
int zone(String nom, double x, double y) {
  const t = 1 / 3, d = 2 / 3;
  return switch (nom) {
    'left-right' => x < t ? -1 : x >= d ? 1 : 0,
    'l-shaped' => y < t || (x < t && y < d) ? -1 : y >= d || x >= d ? 1 : 0,
    'kindle' => y < t ? 0 : x < t ? -1 : 1,
    'edge' => x < t || x >= d ? 1 : y >= d ? -1 : 0,
    _ => 0,
  };
}

/// Une seule matrice pour tous les filtres, dans l'ordre de l'iPad : gris, inversé, chaud, assombri. Rien s'il n'y en a pas.
List<double>? filtres({double sombre = 0, double chaud = 0, bool gris = false, bool inverse = false}) {
  if (sombre < .01 && chaud < .01 && !gris && !inverse) return null;
  const l = [.2126, .7152, .0722];
  final h = chaud.clamp(0.0, 1.0), teinte = [1.0, 1 - .28 * h, 1 - .65 * h], clair = 1 - sombre.clamp(0.0, .85);
  return [
    for (var i = 0; i < 3; i++) ...[
      for (var j = 0; j < 3; j++) (gris ? l[j] : i == j ? 1.0 : 0.0) * (inverse ? -1 : 1) * teinte[i] * clair,
      0.0,
      inverse ? 255 * teinte[i] * clair : 0.0,
    ],
    0.0, 0.0, 0.0, 1.0, 0.0,
  ];
}

/// Partie utile d'une page (gauche, haut, droite, bas, de 0 à 1) : les bords unis, blancs ou noirs, sont retirés.
(double, double, double, double) cadreUtile(Uint8List rgba, int l, int h) {
  const tout = (0.0, 0.0, 1.0, 1.0);
  int gris(int x, int y) {
    final i = (y * l + x) * 4;
    return (rgba[i] * 3 + rgba[i + 1] * 6 + rgba[i + 2]) ~/ 10;
  }

  final noir = [gris(0, 0), gris(l - 1, 0), gris(0, h - 1), gris(l - 1, h - 1)].where((g) => g < 128).length > 2;
  bool vide(Iterable<int> g, int n) => g.where((v) => noir ? v > 40 : v < 215).length <= n ~/ 200;
  bool ligne(int y) => vide(Iterable.generate(l, (x) => gris(x, y)), l);
  bool colonne(int x) => vide(Iterable.generate(h, (y) => gris(x, y)), h);
  var g = 0, a = 0, d = l, b = h;
  while (a < h && ligne(a)) {
    a++;
  }
  if (a == h) return tout;
  while (ligne(b - 1)) {
    b--;
  }
  while (g < l && colonne(g)) {
    g++;
  }
  while (d > g + 1 && colonne(d - 1)) {
    d--;
  }
  // presque rien à garder : sans doute une page de titre, on n'y touche pas
  if (d - g < l * .4 || b - a < h * .4) return tout;
  return (max(0, g - 1) / l, max(0, a - 1) / h, min(l, d + 1) / l, min(h, b + 1) / h);
}
