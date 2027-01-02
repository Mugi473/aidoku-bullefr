// Traduction à l'écran : allumer ou éteindre pour une série, suivi du chapitre, menu du bouton et réglages.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/depot.dart';
import '../coeur/traduction.dart';
import 'allure.dart';
import 'commun.dart';
import 'cles.dart';
import 'convertir.dart';
import 'gardees.dart';
import 'panneau.dart';
import 'serie_reglages.dart';

String _cle(Serie s) => 'traduire.${s.source}.${s.id}';

/// Éteinte au départ, comme sur l'iPad : une série déjà en français n'en a pas besoin.
bool traduite(Depot d, Serie s) => d.reglage(_cle(s), false);

void traduire(BuildContext c, Serie s) {
  final d = Chez.lire(c), m = Chez.moteur(c), oui = !traduite(d, s);
  unawaited(d.regler(_cle(s), oui));
  if (oui && m != null && m.traducteurs.isEmpty) unawaited(m.charger());
}

/// Ce que le moteur prépare en plus de la page affichée.
@immutable
class EnAvance {
  EnAvance(Depot d, Traducteur? t)
      : tout = d.reglage('traduction.tout', true),
        // le chapitre suivant ne sera peut-être jamais lu : il ne doit rien coûter
        suivant = d.reglage('traduction.suivant', true) && !(t?.payant ?? false),
        vite = d.reglage('traduction.vite', true),
        limite = d.reglage('traduction.place', 50) << 30;
  final bool tout, suivant, vite;
  final int limite;
  @override
  bool operator ==(Object other) => other is EnAvance && tout == other.tout && suivant == other.suivant && vite == other.vite && limite == other.limite;
  @override
  int get hashCode => Object.hash(tout, suivant, vite, limite);
}

List<Choix> _choixTraducteur(Traduction m) => [for (final t in m.traducteurs) if (t.pret) choix(t.nom, () => m.choisir(t.id), icone: t.id == m.choisi?.id ? CupertinoIcons.checkmark : null)];

Future<void> menuTraducteur(BuildContext c, Traduction m, {VoidCallback? refaire, VoidCallback? reglages, String? serie}) async {
  if (m.traducteurs.isEmpty) await m.charger();
  if (!c.mounted) return;
  await menu(c, titre: 'Traducteur', [
    ..._choixTraducteur(m),
    if (refaire != null) choix('Refaire cette page', refaire, icone: CupertinoIcons.arrow_counterclockwise),
    if (serie != null) choix('Lexique, personnages et police', () => reglagesSerie(c, serie), icone: CupertinoIcons.person_2),
    if (reglages != null) choix('Réglages de traduction', reglages, icone: CupertinoIcons.gear),
  ]);
}

/// Où en est le chapitre. Un problème est toujours montré ; le reste, seulement avec les barres.
class SuiviTraduction extends StatelessWidget {
  const SuiviTraduction(this.moteur, this.chapitre, this.total, this.page, {super.key, required this.tout});
  final Traduction moteur;
  final String chapitre;
  final int total, page;
  final bool tout;
  @override
  Widget build(BuildContext context) {
    final p = moteur.page(chapitre, page), n = moteur.faites(chapitre);
    final souci = moteur.erreur ?? (p?.etat == 'err' ? p?.message ?? 'Cette page n’a pas pu être traduite.' : null);
    if (souci == null && !tout) return const SizedBox.shrink();
    return Verre(
      dense: true,
      hauteur: 36,
      rayon: 18,
      padding: EdgeInsets.only(left: 16, right: souci == null ? 16 : 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(souci ?? (n >= total ? 'Chapitre traduit' : 'Traduction : $n sur $total'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13))),
        if (souci != null)
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            minimumSize: const Size(0, 32),
            onPressed: moteur.reessayer,
            child: Text('Réessayer', style: TextStyle(fontSize: 13, color: context.accent)),
          ),
      ]),
    );
  }
}

const _places = {10: '10 Go', 20: '20 Go', 50: '50 Go', 100: '100 Go', 200: '200 Go', 0: 'Sans limite'};

String taille(int octets) => octets < 1 << 20 ? '${octets >> 10} Ko' : octets < 1 << 30 ? '${octets >> 20} Mo' : '${(octets / (1 << 30)).toStringAsFixed(1).replaceFirst('.', ',')} Go';

class ReglagesTraduction extends StatefulWidget {
  const ReglagesTraduction({super.key});
  @override
  State<ReglagesTraduction> createState() => _ReglagesTraduction();
}

class _ReglagesTraduction extends State<ReglagesTraduction> {
  late final Traduction m = Chez.moteur(context)!;
  ({int octets, int pages})? place;
  int? textes;
  int tour = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_lire());
  }

  Future<void> _lire() async {
    await m.charger();
    final p = await m.place(), t = await m.textes();
    if (!mounted) return;
    setState(() {
      place = p;
      textes = t;
      tour++;
    });
  }

  Future<void> _effacer() async {
    if (!await confirmer(context, 'Effacer les pages traduites ?', 'Elles partent de ce PC, y compris celles envoyées par ton iPad et ton iPhone. Celles que tu as corrigées à la main restent, ainsi que tes CBZ et ton avancée.', 'Effacer')) return;
    await m.toutEffacer();
    await _lire();
  }

  Future<void> _oublier() async {
    if (!await confirmer(context, 'Effacer les textes gardés ?', 'Une phrase déjà traduite sera redemandée au traducteur. Les pages déjà faites ne changent pas.', 'Effacer')) return;
    await m.oublierTextes();
    await _lire();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: m, builder: (context, _) => _groupe(context));

  Widget _groupe(BuildContext context) {
    final d = Chez.de(context), limite = d.reglage('traduction.place', 50), p = place, cpu = d.reglage('traduction.cpu', false);
    Widget oui(String nom, String cle) => rang(nom, CupertinoSwitch(value: d.reglage('traduction.$cle', true), activeTrackColor: context.accent, onChanged: (v) => d.regler('traduction.$cle', v)));
    Widget liste(String nom, String valeur, List<Choix> Function() l) => Builder(
          builder: (x) => Survol(
            action: () {
              final c = l();
              if (c.isNotEmpty) menu(x, c);
            },
            child: rang(nom, Flexible(child: Text(valeur, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: context.accent)))),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      groupe(context, 'Traduction', [
        liste('Traducteur', m.choisi?.nom ?? (m.erreur == null ? 'Recherche…' : 'Indisponible'), () => _choixTraducteur(m)),
        oui('Traduction rapide', 'vite'),
        oui('Traduire tout le chapitre', 'tout'),
        oui('Préparer le chapitre suivant', 'suivant'),
        oui('Bouton du traducteur sur la fiche', 'bouton'),
        liste('Recherche des bulles', cpu ? 'CPU' : 'GPU', () => [
              for (final (v, n) in [(false, 'GPU, le plus rapide'), (true, 'CPU')])
                choix(n, () async {
                  if (v == cpu) return;
                  await d.regler('traduction.cpu', v);
                  m.relancer();
                }, icone: v == cpu ? CupertinoIcons.checkmark : null),
            ]),
      ], m.erreur ?? 'La traduction s’allume pour chaque série, sur sa fiche ou dans le lecteur. Sans le mode rapide, Gemma relit son texte : c’est plus soigné, mais deux fois plus long. Le chapitre suivant n’est jamais préparé avec un service payant.'),
      groupe(context, 'Traducteurs', [
        lien(context, 'Clés, style et dépense', () => panneau(context, 'Clés, style et dépense', const ClesStyle()), icone: CupertinoIcons.lock),
        lien(context, 'IA sur ce PC', () => panneau(context, 'IA sur ce PC', const IaDuPc()), icone: CupertinoIcons.desktopcomputer),
        lien(context, 'Mes polices', () => panneau(context, 'Mes polices', const MesPolices()), icone: CupertinoIcons.textformat),
      ], 'Lexique, personnages et police d’une série : clic droit sur son bouton de traduction, sur sa fiche ou dans le lecteur.'),
      groupe(context, 'Fichiers', [
        lien(context, 'Convertir PDF, CBR, EPUB… en CBZ', () => panneau(context, 'Convertir en CBZ', const Convertir()), icone: CupertinoIcons.arrow_2_circlepath),
      ], 'Plusieurs fichiers à la fois. Les tomes et chapitres sont rangés par série dans ta bibliothèque.'),
      groupe(context, 'Pages traduites gardées', [
        rang('Place prise', Text(p == null ? '…' : p.pages == 0 ? 'Aucune page' : '${taille(p.octets)}, ${p.pages} ${p.pages > 1 ? 'pages' : 'page'}', style: TextStyle(color: context.gris))),
        liste('Place maximum', _places[limite] ?? '$limite Go', () => [
              for (final e in _places.entries)
                choix(e.value, () async {
                  await d.regler('traduction.place', e.key);
                  await m.limiter(e.key << 30);
                  await _lire();
                }, icone: e.key == limite ? CupertinoIcons.checkmark : null),
            ]),
        if (p != null && p.pages > 0) Survol(action: _effacer, child: rang('Effacer les pages traduites', const Icon(CupertinoIcons.trash, size: 18, color: CupertinoColors.systemRed))),
      ], 'Celles de ce PC, et celles que ton iPad et ton iPhone lui envoient. Un chapitre déjà traduit s’ouvre tout de suite. Quand la place est pleine, les pages lues il y a le plus longtemps partent d’abord.'),
      if (p != null && p.pages > 0) PagesGardees(m, key: ValueKey(tour), change: _lire),
      groupe(context, 'Textes gardés', [
        rang('Phrases déjà traduites', Text(textes == null ? '…' : '$textes', style: TextStyle(color: context.gris))),
        if ((textes ?? 0) > 0) Survol(action: _oublier, child: rang('Effacer les textes gardés', const Icon(CupertinoIcons.trash, size: 18, color: CupertinoColors.systemRed))),
      ], 'Une phrase déjà traduite dans une série est reprise sans rien redemander.'),
    ]);
  }
}
