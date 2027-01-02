// Relevé de mémoire, gardé sur ce PC seulement : rien n'est écrit tant que tout est normal.
import 'dart:io';

class Releve {
  Releve(this.fichier, this.memoire);
  static const seuil = 600 << 20, lignes = 200;
  final File fichier;
  final int Function() memoire;

  void noter(String ou) {
    final m = memoire();
    if (m < seuil) return;
    try {
      fichier.parent.createSync(recursive: true);
      final l = fichier.existsSync() ? fichier.readAsLinesSync() : <String>[];
      l.add('${DateTime.now().toIso8601String().substring(0, 19)}  ${m >> 20} Mo  $ou');
      fichier.writeAsStringSync('${l.skip(l.length > lignes ? l.length - lignes : 0).join('\n')}\n');
    } on FileSystemException catch (_) {}
  }
}
