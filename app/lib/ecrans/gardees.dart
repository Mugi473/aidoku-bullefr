// Pages traduites gardées sur ce PC, par série puis par chapitre, pour effacer ce qui ne sert plus.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/cbz.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'commun.dart';
import 'traducteur.dart';

class PagesGardees extends StatefulWidget {
  const PagesGardees(this.moteur, {super.key, required this.change});
  final Traduction moteur;
  final Future<void> Function() change;
  @override
  State<PagesGardees> createState() => _PagesGardees();
}

class _PagesGardees extends State<PagesGardees> {
  List<SerieGardee> series = const [];
  String? ouverte;

  @override
  void initState() {
    super.initState();
    unawaited(_lire());
  }

  Future<void> _lire() async {
    final l = await widget.moteur.gardees();
    if (mounted) setState(() => series = l);
  }

  static String _nom(SerieGardee s) => s.serie.isEmpty ? 'Autres pages' : s.serie;
  static String _detail(int pages, int octets) => '$pages ${pages > 1 ? 'pages' : 'page'}, ${taille(octets)}';

  Future<void> _effacer(SerieGardee s, [ChapitreGarde? c]) async {
    final quoi = c == null ? _nom(s) : '${_nom(s)}, ${c.chap}';
    if (!await confirmer(context, 'Effacer « $quoi » ?', 'Ses pages traduites partent de ce PC, corrections comprises. Tes fichiers et ton avancée ne changent pas.', 'Effacer')) return;
    await widget.moteur.effacer(s.serie, c?.chap);
    await _lire();
    await widget.change();
  }

  Widget _ligne(String nom, String detail, {required VoidCallback effacer, VoidCallback? action, double retrait = 0, IconData? fleche}) => Survol(
        action: action,
        child: Padding(
          padding: EdgeInsets.only(left: 16 + retrait, right: 4),
          child: SizedBox(
            height: 50,
            child: Row(children: [
              if (fleche != null) Padding(padding: const EdgeInsets.only(right: 10), child: Icon(fleche, size: 15, color: context.gris)),
              Expanded(child: Text(nom, maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 12),
              Text(detail, style: TextStyle(fontSize: 13.5, color: context.gris)),
              Semantics(
                label: 'Effacer $nom',
                button: true,
                child: CupertinoButton(padding: EdgeInsets.zero, minimumSize: const Size(44, 44), onPressed: effacer, child: const Icon(CupertinoIcons.trash, size: 17, color: CupertinoColors.systemRed)),
              ),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (series.isEmpty) return const SizedBox.shrink();
    return groupe(context, 'Par série', [
      for (final s in series) ...[
        _ligne(
          _nom(s), _detail(s.pages, s.octets),
          fleche: s.serie.isEmpty ? null : ouverte == s.serie ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_forward,
          action: s.serie.isEmpty ? null : () => setState(() => ouverte = ouverte == s.serie ? null : s.serie),
          effacer: () => _effacer(s),
        ),
        if (ouverte == s.serie && s.serie.isNotEmpty)
          for (final c in s.chaps.toList()..sort((a, b) => ordreNaturel(a.chap, b.chap))) _ligne(c.chap.isEmpty ? 'Sans numéro' : c.chap, _detail(c.pages, c.octets), retrait: 25, effacer: () => _effacer(s, c)),
      ],
    ], series.any((s) => s.serie.isEmpty) ? '« Autres pages » : envoyées par une ancienne version, sans le nom de leur série.' : null);
  }
}
