// Couverture d'une série : image rangée avec les CBZ, première page, ou adresse donnée par l'iPad. Gardée sur le disque.
import 'dart:io';
import 'dart:isolate';

import 'cbz.dart';
import 'depot.dart';
import 'fichiers.dart';

class Couvertures {
  Couvertures(this.dossier);
  final Directory dossier;
  final _connues = <String, Future<String?>>{};

  Future<String?> de(Serie s) {
    final c = s.chapitres.where((c) => c.chemin != null && c.surPC).firstOrNull;
    final origine = s.locale ? '${s.dossier}|${c?.chemin}' : s.entree?.couverture ?? '';
    return _connues['${s.cle}|$origine'] ??= _faire(s, c?.chemin, origine).catchError((_) => null);
  }

  Future<String?> _faire(Serie s, String? cbz, String origine) async {
    if (s.locale && s.dossier != null && Directory(s.dossier!).existsSync()) {
      await for (final f in Directory(s.dossier!).list()) {
        if (RegExp(r'^cover\.(jpe?g|png|webp)$', caseSensitive: false).hasMatch(nomDe(f.path)) && surLeDisque(f.path)) return f.path;
      }
    }
    var h = 0xcbf29ce484222325;
    for (final c in origine.codeUnits) {
      h = (h ^ c) * 0x100000001b3;
    }
    final f = File('${dossier.path}/${h.toUnsigned(64).toRadixString(16)}');
    if (f.existsSync()) return f.path;
    List<int>? d;
    if (s.locale) {
      if (cbz == null) return null;
      d = await Isolate.run(() {
        final p = lireCbz(cbz);
        return p.isEmpty ? null : lirePage(cbz, p.first);
      });
    } else {
      final u = Uri.tryParse(origine);
      if (u == null || u.scheme != 'https') return null;
      d = await _charger(u, s.entree?.url);
    }
    if (d == null || d.isEmpty) return null;
    dossier.createSync(recursive: true);
    final t = File('${f.path}.tmp');
    await t.writeAsBytes(d);
    await t.rename(f.path);
    return f.path;
  }

  Future<List<int>?> _charger(Uri u, String? page) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final q = await c.getUrl(u);
      if (page != null && page.startsWith('https://')) q.headers.set('referer', page);
      final r = await q.close().timeout(const Duration(seconds: 20));
      if (r.statusCode != 200 || !(r.headers.contentType?.mimeType.startsWith('image/') ?? false)) return null;
      final d = <int>[];
      await for (final x in r.timeout(const Duration(seconds: 20))) {
        d.addAll(x);
        if (d.length > 15 << 20) return null;
      }
      return d;
    } finally {
      c.close(force: true);
    }
  }
}
