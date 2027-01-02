// Fichiers de synchronisation partagés avec l'iPad et l'iPhone : même format, mêmes règles que CloudFolder.swift, LibrarySync.swift et ChapterBookmarks.swift.
import 'dart:convert';

/// iOS compte les secondes depuis le 1er janvier 2001.
const _ecart = 978307200;
double versApple(DateTime d) => d.millisecondsSinceEpoch / 1000 - _ecart;
DateTime deApple(double d) => DateTime.fromMillisecondsSinceEpoch(((d + _ecart) * 1000).round());

String cleSerie(String source, String serie) => '$source\u0001$serie';

class Lecture {
  const Lecture({required this.source, required this.serie, required this.chapitre, required this.page, required this.total, required this.date, this.fini = false, this.retire = false});
  Lecture.deJson(Map<String, dynamic> j)
      : source = j['source'] as String,
        serie = j['manga'] as String,
        chapitre = j['chapter'] as String,
        page = (j['page'] as num).toInt(),
        total = (j['total'] as num).toInt(),
        date = (j['date'] as num).toDouble(),
        fini = j['completed'] as bool,
        retire = j['removed'] as bool? ?? false;

  /// `chapitre` : nom du CBZ pour un fichier, sinon l'identifiant donné par la source. « * » : toute la série.
  final String source, serie, chapitre;
  /// -1 : marqué comme lu, sans avoir été ouvert.
  final int page, total;
  final double date;
  final bool fini, retire;

  String get cle => '${cleSerie(source, serie)}\u0001$chapitre';
  Map<String, dynamic> versJson() => {
        'source': source,
        'manga': serie,
        'chapter': chapitre,
        'page': page,
        'total': total,
        'date': date,
        'completed': fini,
        if (retire) 'removed': true,
      };
}

class Entree {
  const Entree({required this.source, required this.serie, required this.titre, this.couverture, this.url, this.sens = 0, this.adulte = 0, this.categories = const [], required this.date, this.retire = false});
  Entree.deJson(Map<String, dynamic> j)
      : source = j['source'] as String,
        serie = j['manga'] as String,
        titre = j['title'] as String,
        couverture = j['cover'] as String?,
        url = j['url'] as String?,
        sens = (j['viewer'] as num).toInt(),
        adulte = (j['nsfw'] as num).toInt(),
        categories = [...(j['categories'] as List).cast<String>()],
        date = (j['date'] as num).toDouble(),
        retire = j['isRemoved'] as bool? ?? false;

  final String source, serie, titre;
  final String? couverture, url;
  final int sens, adulte;
  final List<String> categories;
  final double date;
  final bool retire;

  String get cle => cleSerie(source, serie);
  Entree change({List<String>? categories, bool? retire, required double date}) => Entree(
      source: source, serie: serie, titre: titre, couverture: couverture, url: url, sens: sens, adulte: adulte, categories: categories ?? this.categories, date: date, retire: retire ?? this.retire);
  Map<String, dynamic> versJson() => {
        'source': source,
        'manga': serie,
        'title': titre,
        'cover': ?couverture,
        'url': ?url,
        'viewer': sens,
        'nsfw': adulte,
        'categories': categories,
        'date': date,
        'isRemoved': retire,
      };
}

class Marque {
  const Marque({required this.source, required this.serie, required this.chapitre, required this.date, this.retire = false});
  Marque.deJson(Map<String, dynamic> j)
      : source = j['source'] as String,
        serie = j['manga'] as String,
        chapitre = j['chapter'] as String,
        date = (j['date'] as num).toDouble(),
        retire = j['isRemoved'] as bool? ?? false;
  final String source, serie, chapitre;
  final double date;
  final bool retire;
  String get cle => '${cleSerie(source, serie)}\u0001$chapitre';
  Map<String, dynamic> versJson() => {'source': source, 'manga': serie, 'chapter': chapitre, 'date': date, 'isRemoved': retire};
}

/// Ce qui est abîmé, ou écrit par une version future, est laissé de côté.
List<T> lireListe<T>(String texte, String nom, T Function(Map<String, dynamic>) lire) {
  final r = <T>[];
  try {
    for (final x in (jsonDecode(texte) as Map)[nom] as List) {
      try {
        r.add(lire(x as Map<String, dynamic>));
      } catch (_) {}
    }
  } catch (_) {}
  return r;
}

Map<String, T> _recents<T>(Iterable<T> l, String Function(T) cle, double Function(T) date) {
  final r = <String, T>{};
  for (final x in l) {
    final c = r[cle(x)];
    if (c == null || date(x) > date(c)) r[cle(x)] = x;
  }
  return r;
}

/// La lecture la plus récente gagne. Un chapitre terminé quelque part le reste, sauf s'il est marqué non lu ensuite.
List<Lecture> fusionLectures(Iterable<Lecture> toutes) {
  final retraits = _recents(toutes.where((l) => l.retire), (l) => l.cle, (l) => l.date);
  double retrait(Lecture l) => [l.cle, '${cleSerie(l.source, l.serie)}\u0001*', '*\u0001*\u0001*'].map((c) => retraits[c]?.date ?? double.negativeInfinity).reduce((a, b) => a > b ? a : b);
  final gardees = [for (final l in toutes) if (!l.retire && retrait(l) < l.date) l];
  final finis = {for (final l in gardees) if (l.fini) l.cle};
  return [
    for (final l in _recents(gardees, (l) => l.cle, (l) => l.date).values)
      if (l.fini || !finis.contains(l.cle)) l else Lecture(source: l.source, serie: l.serie, chapitre: l.chapitre, page: l.page, total: l.total, date: l.date, fini: true),
  ];
}

List<Entree> fusionEntrees(Iterable<Entree> l) => _recents(l, (e) => e.cle, (e) => e.date).values.toList();
List<Marque> fusionMarques(Iterable<Marque> l) => _recents(l, (e) => e.cle, (e) => e.date).values.toList();
