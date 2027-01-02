// Clés des services en ligne, style, dépense, et modèles d'IA installés sur ce PC. Le moteur garde les données, ces écrans les montrent.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../coeur/traduction.dart';
import 'allure.dart';
import 'commun.dart';
import 'panneau.dart';

class Service {
  const Service({required this.id, required this.nom, required this.site, required this.info, required this.cle, required this.modeles});
  final String id, nom, site, info;
  final bool cle;
  final List<(String, String)> modeles;
  factory Service.lire(Map<Object?, Object?> j) => Service(
        id: j['id'] as String, nom: j['nom'] as String, site: j['site'] as String, info: j['info'] as String, cle: j['cle'] as bool,
        modeles: [for (final m in j['modeles'] as List) (m['nom'] as String, m['prix'] as String)],
      );
}

/// « 500000 » devient « 500 000 ».
String milliers(int n) => '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ' ');

const _styles = {'libre': 'Adaptation libre', '': 'Naturel', 'fidele': 'Fidèle au texte'};

class ClesStyle extends StatefulWidget {
  const ClesStyle({super.key});
  @override
  State<ClesStyle> createState() => _ClesStyle();
}

class _ClesStyle extends State<ClesStyle> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  final plafond = TextEditingController();
  List<Service> services = const [];
  String style = 'libre', avant = '';
  String? erreur;

  @override
  Future<void> lire() async {
    final v = await m.reglage('cles');
    services = [for (final s in v['services'] as List) Service.lire(s as Map)];
    style = v['style'] as String;
    plafond.text = avant = '${v['plafond']}'.replaceFirst('.', ',');
  }

  Future<void> _style(String v) async {
    final a = style;
    setState(() => style = v);
    try {
      await m.reglage('style', {'v': v});
      await m.revoir();
    } catch (e) {
      if (mounted) setState(() { style = a; erreur = raison(e); });
    }
  }

  /// Aussi à la fermeture : l'écran n'est alors plus là pour montrer l'erreur, l'ancien plafond reste.
  Future<void> _plafond() async {
    if (!pret || plafond.text == avant) return;
    final v = double.tryParse(plafond.text.trim().replaceFirst(',', '.'));
    if (v == null || v <= 0 || !v.isFinite) {
      plafond.text = avant;
      if (mounted) setState(() => erreur = 'Indique un plafond supérieur à 0.');
      return;
    }
    avant = plafond.text;
    try {
      await m.reglage('plafond', {'v': v});
      if (mounted) setState(() => erreur = null);
    } catch (e) {
      if (mounted) setState(() => erreur = raison(e));
    }
  }

  @override
  void deactivate() {
    unawaited(_plafond());
    super.deactivate();
  }

  @override
  void dispose() {
    plafond.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (erreur != null) rouge(context, erreur!),
      groupe(context, 'Services en ligne', [
        for (final s in services)
          lien(context, s.nom, () async {
            await panneau(context, s.nom, CleService(s));
            await charger();
            await m.charger();
          }, detail: s.cle ? 'Clé enregistrée' : 'Aucune clé'),
      ], 'Les clés sont chiffrées et restent sur ce PC.'),
      groupe(context, 'Style', [
        for (final e in _styles.entries)
          Survol(action: e.key == style ? null : () => _style(e.key), child: rang(e.value, e.key == style ? Icon(CupertinoIcons.checkmark, size: 18, color: context.accent) : const SizedBox.shrink())),
      ], 'Pour Gemma, Gemini, ChatGPT et Claude. L’adaptation libre se lit comme une édition française, « Naturel » reste plus proche de l’anglais.'),
      groupe(context, 'Dépense', [
        rang('Plafond', SizedBox(width: 120, child: Row(children: [Expanded(child: champ(context, plafond, '5', cote: TextAlign.right, fini: (_) => _plafond())), const SizedBox(width: 6), Text('\$', style: TextStyle(color: context.gris))]))),
      ], 'Dépense maximale à chaque ouverture de l’app, avec les services payants.'),
    ]);
  }
}

/// Clé d'un service, avec le prix de ses modèles.
class CleService extends StatefulWidget {
  const CleService(this.service, {super.key});
  final Service service;
  @override
  State<CleService> createState() => _CleService();
}

class _CleService extends State<CleService> {
  late final Traduction m = Chez.moteur(context)!;
  late final Service s = widget.service;
  late bool cle = s.cle;
  final saisie = TextEditingController();
  bool occupe = false, rate = false;
  String? message, quota;

  @override
  void initState() {
    super.initState();
    unawaited(_quota());
  }

  @override
  void dispose() {
    saisie.dispose();
    super.dispose();
  }

  Future<void> _quota() async {
    if (s.id != 'deepl' || !cle) return;
    try {
      final q = await m.reglage('quota');
      if (mounted) setState(() => quota = '${milliers(q['utilises'] as int)} sur ${milliers(q['limite'] as int)}');
    } catch (_) {}
  }

  Future<void> _faire(String q, Map<String, Object?> o, String dit, bool reste) async {
    if (occupe) return;
    setState(() { occupe = true; message = null; });
    try {
      await m.reglage(q, {'service': s.id, ...o});
      await m.revoir();
      if (!mounted) return;
      saisie.clear();
      setState(() { cle = reste; message = dit; rate = false; quota = null; });
      unawaited(_quota());
    } catch (e) {
      if (mounted) setState(() { message = raison(e); rate = true; });
    }
    if (mounted) setState(() => occupe = false);
  }

  void _garder() {
    if (saisie.text.trim().isNotEmpty) unawaited(_faire('cle', {'v': saisie.text.trim()}, 'Clé vérifiée et enregistrée.', true));
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        groupe(context, 'Clé API', [
          Padding(padding: const EdgeInsets.all(10), child: champ(context, saisie, cle ? 'Remplacer la clé enregistrée' : 'Colle ta clé ici', cache: true, change: (_) => setState(() {}), fini: (_) => _garder())),
          geste(context, occupe ? 'Vérification…' : 'Enregistrer', occupe || saisie.text.trim().isEmpty ? null : _garder),
          if (cle)
            geste(context, 'Supprimer la clé', occupe ? null : () async {
              if (await confirmer(context, 'Supprimer la clé de ce PC ?', '', 'Supprimer')) await _faire('cle-retiree', {}, 'Clé supprimée de ce PC.', false);
            }, rouge: true),
        ]),
        if (message != null) rate ? rouge(context, message!) : Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 18), child: Text(message!, style: TextStyle(color: context.gris))),
        groupe(context, 'Créer une clé', [
          geste(context, s.site, () => ouvrirSite(s.site), icone: CupertinoIcons.compass),
          if (quota != null) rang('Caractères utilisés', Text(quota!, style: TextStyle(color: context.gris))),
        ], s.info),
        if (s.modeles.isNotEmpty)
          groupe(context, 'Chapitre de 20 pages, environ', [
            for (final (n, p) in s.modeles) rang(n, Text(p, style: TextStyle(color: context.gris))),
          ], '${['deepl', 'gemini'].contains(s.id) ? '0 \$ dans la limite de l’offre gratuite. ' : ''}Tarifs relevés le 27 décembre 2026.'),
      ]);
}

/// Où en est un téléchargement. Un modèle arrive en plusieurs parties.
class Telechargement {
  final _parts = <String, (int, int)>{};
  bool fini = false;
  String? erreur;

  void lire(Map<Object?, Object?> j) {
    if (j['error'] is String) erreur = j['error'] as String;
    fini = j['status'] == 'success';
    if (j['total'] is int) _parts[j['digest'] as String? ?? ''] = (j['completed'] as int? ?? 0, j['total'] as int);
  }

  double get avance {
    final t = _parts.values.fold(0, (a, p) => a + p.$2);
    return t == 0 ? 0 : _parts.values.fold(0, (a, p) => a + p.$1) / t;
  }
}

class IaDuPc extends StatefulWidget {
  const IaDuPc({super.key});
  @override
  State<IaDuPc> createState() => _IaDuPc();
}

class _IaDuPc extends State<IaDuPc> with Charge {
  late final Traduction m = Chez.moteur(context)!;
  List<({String id, String nom, String info, String taille})> modeles = const [];
  Set<String> la = const {};
  bool ouvert = false, installe = false;
  int gpu = -1;
  String? encours, message;
  Telechargement? recu;
  StreamSubscription<Object?>? flux;

  @override
  Future<void> lire() async {
    if (modeles.isEmpty) modeles = [for (final x in await m.fonction('locaux') as List) (id: x['id'] as String, nom: x['nom'] as String, info: x['info'] as String, taille: x['taille'] as String)];
    final e = await m.demander('GET', 'local?start=1') as Map;
    ouvert = e['up'] as bool;
    installe = e['installed'] as bool;
    la = {...(e['models'] as List).cast<String>()};
    gpu = e['gpu'] as int;
    await m.charger();
  }

  @override
  void dispose() {
    unawaited(flux?.cancel());
    super.dispose();
  }

  void _installer(({String id, String nom, String info, String taille}) x) {
    final t = Telechargement();
    void fin(String? dit) {
      flux = null;
      if (!mounted) return;
      setState(() { encours = null; message = dit; });
      unawaited(charger());
    }

    setState(() { encours = x.id; recu = t; message = null; });
    flux = m.flux('POST', 'local/pull?m=${Uri.encodeQueryComponent(x.id)}').listen(
      (j) {
        t.lire(j);
        if (mounted) setState(() {});
      },
      onError: (Object e) => fin(raison(e)),
      onDone: () => fin(t.erreur ?? (t.fini ? '${x.nom} est installé.' : 'Téléchargement interrompu. Relance-le, il reprendra où il en était.')),
      cancelOnError: true,
    );
  }

  Future<void> _supprimer(({String id, String nom, String info, String taille}) x) async {
    if (!await confirmer(context, 'Supprimer ${x.nom} de ce PC ?', 'Cela libère ${x.taille}. Pour t’en resservir, il faudra le télécharger de nouveau.', 'Supprimer')) return;
    try {
      await m.demander('DELETE', 'local/model?m=${Uri.encodeQueryComponent(x.id)}');
      message = '${x.nom} est supprimé.';
    } catch (e) {
      message = raison(e);
    }
    await charger();
  }

  Widget _bouton(String t, VoidCallback? a, {bool rouge = false}) => CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(0, 36),
        onPressed: a,
        child: Text(t, style: TextStyle(fontSize: 14, color: a == null ? context.gris : rouge ? CupertinoColors.systemRed.resolveFrom(context) : context.accent)),
      );

  @override
  Widget build(BuildContext context) {
    if (!pret) return attente(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!ouvert)
        groupe(context, 'Ollama', [
          if (!installe) geste(context, 'Télécharger Ollama', () => m.demander('POST', 'local/site').ignore(), icone: CupertinoIcons.arrow_down_circle),
          geste(context, 'Vérifier', charger, icone: CupertinoIcons.arrow_clockwise),
        ], installe ? 'Ollama ne démarre pas. Lance-le depuis le menu Démarrer, puis vérifie.' : 'Gemma marche avec Ollama, un programme gratuit. Installe-le, puis reviens ici.'),
      if (message != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 18), child: Text(message!)),
      groupe(context, 'Modèles', [
        for (final x in modeles)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 6, 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.rich(TextSpan(children: [TextSpan(text: x.nom, style: const TextStyle(fontWeight: FontWeight.w600)), TextSpan(text: '  ${x.taille}', style: TextStyle(fontSize: 13, color: context.gris))])),
                  Text(x.info, style: TextStyle(fontSize: 13, color: context.gris)),
                  if (encours == x.id)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(children: [Expanded(child: Jauge(recu!.avance)), const SizedBox(width: 10), Text('${(recu!.avance * 100).floor()} %', style: const TextStyle(fontSize: 13))]),
                    ),
                ]),
              ),
              if (encours == x.id)
                _bouton('Arrêter', () {
                  unawaited(flux?.cancel());
                  flux = null;
                  setState(() { encours = null; message = 'Téléchargement arrêté. Il reprendra où il en était.'; });
                })
              else if (la.contains(x.id)) ...[
                if (m.choisi?.id == x.id)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Icon(CupertinoIcons.checkmark, size: 18, color: context.accent, semanticLabel: 'Utilisé'))
                else
                  _bouton('Utiliser', () async {
                    await m.choisir(x.id);
                    if (mounted) setState(() {});
                  }),
                _bouton('Supprimer', encours == null ? () => _supprimer(x) : null, rouge: true),
              ] else
                _bouton('Installer', ouvert && encours == null ? () => _installer(x) : null),
            ]),
          ),
      ], 'Gratuit, sans quota, et rien ne quitte ton PC.'),
      groupe(context, 'Mémoire du GPU', [
        if (gpu >= 0) rang('Modèle chargé', Text(gpu >= 99 ? 'En entier dans le GPU' : '$gpu % dans le GPU', style: TextStyle(color: context.gris))),
        geste(context, 'Libérer la mémoire du GPU', ouvert
            ? () async {
                await m.demander('POST', 'local/free').catchError((Object _) => null);
                message = 'Mémoire du GPU libérée.';
                await charger();
              }
            : null),
      ], 'Le modèle la libère de lui-même après 10 minutes sans traduction, ou quand tu fermes Yomibulle.'),
    ]);
  }
}

class Jauge extends StatelessWidget {
  const Jauge(this.v, {super.key});
  final double v;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: Container(height: 6, color: context.rempli, alignment: Alignment.centerLeft, child: FractionallySizedBox(widthFactor: v.clamp(0, 1), heightFactor: 1, child: ColoredBox(color: context.accent))),
      );
}
