// Lire un CBZ sans tout charger, et deviner la série et le numéro d'après le nom du fichier.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

final _image = RegExp(r'\.(jpe?g|png|webp|gif|bmp)$', caseSensitive: false);

class PageCbz {
  const PageCbz(this.nom, this.debut, this.taille, this.compresse);
  final String nom;
  final int debut, taille;
  final bool compresse;
}

/// Pages d'un CBZ, dans l'ordre. Seul le sommaire, à la fin du fichier, est lu.
List<PageCbz> lireCbz(String chemin) {
  final f = File(chemin).openSync();
  try {
    final n = f.lengthSync(), t = n < 65558 ? n : 65558;
    f.setPositionSync(n - t);
    final fin = f.readSync(t), b = ByteData.sublistView(fin);
    var i = t - 22;
    while (i >= 0 && b.getUint32(i, Endian.little) != 0x06054b50) {
      i--;
    }
    if (i < 0) throw const FormatException('Ce fichier n’est pas un CBZ lisible.');
    final taille = b.getUint32(i + 12, Endian.little), debut = b.getUint32(i + 16, Endian.little);
    if (debut + taille > n) throw const FormatException('Ce CBZ est incomplet.');
    f.setPositionSync(debut);
    final s = f.readSync(taille), c = ByteData.sublistView(s);
    final r = <PageCbz>[];
    var p = 0;
    while (p + 46 <= s.length && c.getUint32(p, Endian.little) == 0x02014b50) {
      final drapeaux = c.getUint16(p + 8, Endian.little), mode = c.getUint16(p + 10, Endian.little), ln = c.getUint16(p + 28, Endian.little);
      final octets = s.sublist(p + 46, p + 46 + ln);
      final nom = drapeaux & 0x800 != 0 ? utf8.decode(octets, allowMalformed: true) : latin1.decode(octets);
      final parasite = nom.startsWith('__MACOSX') || nom.split('/').last.startsWith('.');
      if (_image.hasMatch(nom) && !parasite && (mode == 0 || mode == 8) && drapeaux & 1 == 0) {
        r.add(PageCbz(nom, c.getUint32(p + 42, Endian.little), c.getUint32(p + 20, Endian.little), mode == 8));
      }
      p += 46 + ln + c.getUint16(p + 30, Endian.little) + c.getUint16(p + 32, Endian.little);
    }
    return r..sort((a, b) => ordreNaturel(a.nom, b.nom));
  } on RangeError {
    throw const FormatException('Ce CBZ est abîmé.');
  } finally {
    f.closeSync();
  }
}

Uint8List lirePage(String chemin, PageCbz p) {
  final f = File(chemin).openSync();
  try {
    f.setPositionSync(p.debut);
    final t = ByteData.sublistView(f.readSync(30));
    f.setPositionSync(p.debut + 30 + t.getUint16(26, Endian.little) + t.getUint16(28, Endian.little));
    final d = f.readSync(p.taille);
    return p.compresse ? Uint8List.fromList(ZLibDecoder(raw: true).convert(d)) : d;
  } finally {
    f.closeSync();
  }
}

/// Début d'une page, assez pour connaître sa taille.
Uint8List _debutPage(RandomAccessFile f, PageCbz p, int n) {
  f.setPositionSync(p.debut);
  final t = ByteData.sublistView(f.readSync(30));
  f.setPositionSync(p.debut + 30 + t.getUint16(26, Endian.little) + t.getUint16(28, Endian.little));
  final d = f.readSync(n < p.taille ? n : p.taille);
  if (!p.compresse) return d;
  final z = RawZLibFilter.inflateFilter(raw: true)..process(d, 0, d.length), r = BytesBuilder();
  for (List<int>? x; r.length < n && (x = z.processed(flush: false)) != null;) {
    r.add(x!);
  }
  return r.takeBytes();
}

/// Largeur et hauteur d'une image, lues dans son en-tête. Rien si elles n'y sont pas.
(int, int)? tailleImage(Uint8List d) {
  final b = ByteData.sublistView(d);
  try {
    if (b.getUint32(0) == 0x89504E47) return (b.getUint32(16), b.getUint32(20));
    if (b.getUint32(0) == 0x47494638) return (b.getUint16(6, Endian.little), b.getUint16(8, Endian.little));
    if (b.getUint16(0) == 0x424D) return (b.getInt32(18, Endian.little), b.getInt32(22, Endian.little).abs());
    if (b.getUint32(0) == 0x52494646) {
      int n24(int i) => d[i] | d[i + 1] << 8 | d[i + 2] << 16;
      switch (b.getUint32(12)) {
        case 0x56503858:
          return (n24(24) + 1, n24(27) + 1);
        case 0x5650384C:
          final n = b.getUint32(21, Endian.little);
          return ((n & 0x3FFF) + 1, (n >> 14 & 0x3FFF) + 1);
        case 0x56503820:
          return (b.getUint16(26, Endian.little) & 0x3FFF, b.getUint16(28, Endian.little) & 0x3FFF);
      }
    }
    if (b.getUint16(0) == 0xFFD8) {
      for (var i = 2;;) {
        final m = d[i + 1];
        if (d[i] != 0xFF) return null;
        if (m == 0xFF) {
          i++;
        } else if (m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) {
          return (b.getUint16(i + 7), b.getUint16(i + 5));
        } else {
          i += 2 + b.getUint16(i + 2);
        }
      }
    }
  } on RangeError catch (_) {}
  return null;
}

/// Pages d'un CBZ et leurs tailles, lues à part pour ne jamais retenir l'écran.
Future<List<(PageCbz, int, int)>> ouvrirCbz(String chemin) => Isolate.run(() {
      final l = lireCbz(chemin), f = File(chemin).openSync();
      try {
        return [
          for (final p in l)
            () {
              (int, int)? t;
              try {
                t = tailleImage(_debutPage(f, p, 16 << 10)) ?? tailleImage(lirePage(chemin, p));
              } catch (_) {}
              // une page illisible garde une place, pour que les autres soient bien numérotées
              return t == null || t.$1 < 1 || t.$2 < 1 ? (p, 2, 3) : (p, t.$1, t.$2);
            }(),
        ];
      } finally {
        f.closeSync();
      }
    });

final _chiffres = RegExp(r'\d+');
String _naturel(String s) => s.toLowerCase().replaceAllMapped(_chiffres, (m) => m[0]!.replaceFirst(RegExp(r'^0+(?=\d)'), '').padLeft(12, '0'));

/// « page 10 » après « page 2 ».
int ordreNaturel(String a, String b) => _naturel(a).compareTo(_naturel(b));

final _volume = RegExp(r'(?<![a-zà-ÿ])(?:tome|volume|vol|t|v)[ ._-]*(\d+(?:\.\d+)?)', caseSensitive: false);
final _chapitre = RegExp(r'(?:(?<![a-zà-ÿ])(?:chapitre|chapter|chap|ch|c|[ée]pisode|ep)|#)[ ._-]*(\d+(?:\.\d+)?)', caseSensitive: false);
final _nombre = RegExp(r'(?<![\d.a-zà-ÿ])\d+(?:\.\d+)?(?![\da-zà-ÿ])', caseSensitive: false);

String _nettoie(String nom) => nom.replaceFirst(RegExp(r'\.(cbz|zip)$', caseSensitive: false), '').replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), '').trim();
String _n(String s) => s.replaceFirst(RegExp(r'^0+(?=\d)'), '').replaceFirst(RegExp(r'\.0+$'), '');

({String? volume, String? chapitre}) numeros(String fichier) {
  final s = _nettoie(fichier), v = _volume.firstMatch(s)?[1], seul = v == null ? _nombre.allMatches(s).lastOrNull : null;
  final c = _chapitre.firstMatch(s)?[1] ?? seul?.group(0);
  return (volume: v == null ? null : _n(v), chapitre: c == null ? null : _n(c));
}

String titreChapitre(String fichier) {
  final n = numeros(fichier);
  if (n.volume != null && n.chapitre != null) return 'Vol. ${n.volume} Ch.${n.chapitre}';
  if (n.volume != null) return 'Volume ${n.volume}';
  return n.chapitre != null ? 'Chapitre ${n.chapitre}' : _nettoie(fichier);
}

/// Série d'un CBZ ajouté à la main : le début de son nom, sinon celui de son dossier.
String serieDe(String chemin) {
  final m = chemin.split(RegExp(r'[\\/]')), s = _nettoie(m.last);
  final coupe = _volume.firstMatch(s)?.start ?? _chapitre.firstMatch(s)?.start ?? _nombre.allMatches(s).lastOrNull?.start ?? s.length;
  final nom = s.substring(0, coupe).replaceAll('_', ' ').replaceAll(RegExp(r'[ .,:-]+$'), '').trim();
  return nom.isNotEmpty ? nom : m.length > 1 ? m[m.length - 2] : s;
}

final _adresse = RegExp(r'(?<![a-z])(?:chapitre|chapter|chap|episode|ch)[-_/ ]*(\d+(?:[.-]\d+)?)/?$', caseSensitive: false);

/// Un identifiant de chapitre en ligne ne donne un numéro que s'il le dit clairement.
String? titreEnLigne(String id, {String source = '', String serie = ''}) {
  // l'adresse du chapitre est parfois celle de la série, suivie du numéro ; chez Webtoon, c'est le numéro seul
  final reste = source == 'multi.webtoon' ? id : serie.isNotEmpty && id.length > serie.length && id.startsWith(serie) ? id.substring(serie.length) : '';
  final n = _adresse.firstMatch(id)?[1] ?? RegExp(r'^/?(\d{1,4}(?:[.-]\d+)?)/?$').firstMatch(reste)?[1];
  return n == null ? null : 'Chapitre ${_n(n.replaceFirst('-', '.'))}';
}
