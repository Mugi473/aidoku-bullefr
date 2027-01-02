// Yomibulle pour Windows : onglets, barres et synchronisation. Le moteur de traduction est un programme à part (dossier pc).
import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import 'coeur/couvertures.dart';
import 'coeur/depot.dart';
import 'coeur/raccourcis.dart';
import 'coeur/releve.dart';
import 'coeur/traduction.dart';
import 'ecrans/allure.dart';
import 'ecrans/bibliotheque.dart';
import 'ecrans/commun.dart';
import 'ecrans/couleur.dart';
import 'ecrans/fiche.dart';
import 'ecrans/historique.dart';
import 'ecrans/lecteur.dart';
import 'ecrans/raccourcis.dart';
import 'ecrans/reglages.dart';
import 'essai.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // environ 150 couvertures : bien plus que l'écran n'en montre, même avec une grande bibliothèque
  final images = PaintingBinding.instance.imageCache..maximumSizeBytes = 150 << 20;
  final e = Platform.environment, maison = e['USERPROFILE'] ?? '.';
  final donnees = e['BULLEFR_DATA'] ?? '${e['LOCALAPPDATA']}/BulleFR';
  final depot = Depot(donnees: donnees, drive: e['YOMIBULLE_DRIVE'] ?? '$maison/iCloudDrive', cbzParDefaut: e['BULLEFR_DATA'] != null ? '$donnees/cbz' : '$maison/Documents/Yomibulle CBZ');
  final moteur = e['YOMIBULLE_MOTEUR'] ?? '${File(Platform.resolvedExecutable).parent.path}/moteur/Yomibulle.exe';
  final traduction = File(moteur).existsSync() ? Traduction(() => lancerMoteur(moteur, donnees, cpu: depot.reglage('traduction.cpu', false), place: depot.reglage('traduction.place', 50))) : null;
  // un appareil est relié : il doit pouvoir joindre ce PC dès que l'app est ouverte
  if (File('$donnees/appareils.bin').existsSync()) traduction?.garder();
  final releve = Releve(File('$donnees/app/memoire.txt'), () => ProcessInfo.currentRss);
  Timer.periodic(const Duration(minutes: 1), (_) => releve.noter('${depot.enLecture ? 'lecteur' : 'hors lecture'}, couvertures ${images.currentSizeBytes >> 20} Mo, moteur ${traduction == null ? 'absent' : 'présent'}'));
  runApp(Chez(depot: depot, traduction: traduction, couvertures: Couvertures(depot.couvertures), child: const RepaintBoundary(child: App())));
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    final b = switch (Chez.de(context).reglage('theme', 'systeme')) { 'clair' => Brightness.light, 'sombre' => Brightness.dark, _ => MediaQuery.platformBrightnessOf(context) };
    final texte = b == Brightness.dark ? CupertinoColors.white : CupertinoColors.black;
    return CupertinoApp(
      title: 'Yomibulle',
      debugShowCheckedModeBanner: false,
      theme: CupertinoThemeData(
        brightness: b,
        primaryColor: couleurTheme(Chez.de(context).reglage('couleur', 'rose')),
        scaffoldBackgroundColor: b == Brightness.dark ? CupertinoColors.black : CupertinoColors.white,
        textTheme: CupertinoTextThemeData(textStyle: TextStyle(fontFamily: 'Segoe UI Variable Text', fontSize: 15, color: texte)),
      ),
      home: const Accueil(),
    );
  }
}

enum Onglet {
  bibliotheque('Bibliothèque', CupertinoIcons.book_fill),
  historique('Historique', CupertinoIcons.clock_fill),
  reglages('Paramètres', CupertinoIcons.gear_alt_fill),
  recherche('Recherche', CupertinoIcons.search);

  const Onglet(this.nom, this.icone);
  final String nom;
  final IconData icone;
}

class Accueil extends StatefulWidget {
  const Accueil({super.key});
  @override
  State<Accueil> createState() => AccueilState();
}

class AccueilState extends State<Accueil> with WidgetsBindingObserver {
  var onglet = Onglet.bibliotheque;
  final fiches = <Onglet, (String, String)?>{};
  final vus = {Onglet.bibliotheque};
  final recherche = TextEditingController(), champ = FocusNode(), clavier = FocusNode();
  final cles = {for (final o in Onglet.values) o: GlobalKey()}, parametres = GlobalKey<ReglagesState>();
  late final Timer veille;
  late final Depot depot = Chez.lire(context);
  bool occupe = false, synchronise = false;
  int tours = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    recherche.addListener(() => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await depot.relire();
      if (mounted && Essai.dossier != null) await Essai(this).lancer();
    });
    // les fichiers des autres appareils sont surveillés ; les CBZ sont recomptés chaque minute
    veille = Timer.periodic(const Duration(seconds: 4), (_) async {
      if (depot.enLecture) return;
      if (++tours % 15 == 0 || await depot.aBouge()) await depot.relire();
    });
  }

  @override
  void dispose() {
    veille.cancel();
    WidgetsBinding.instance.removeObserver(this);
    for (final x in [recherche, champ, clavier]) {
      x.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !depot.enLecture) depot.relire();
  }

  void aller(Onglet o) => setState(() {
        if (o == onglet) fiches[o] = null;
        onglet = o;
        vus.add(o);
        if (o == Onglet.recherche) WidgetsBinding.instance.addPostFrameCallback((_) => champ.requestFocus());
      });
  void ouvrir(Serie s) => setState(() => fiches[onglet] = (s.source, s.id));
  void retour() => setState(() => fiches[onglet] = null);
  void ouvrirReglages(Rubrique r) {
    setState(() {
      onglet = Onglet.reglages;
      vus.add(onglet);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => parametres.currentState?.choisir(r));
  }

  KeyEventResult touche(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final h = HardwareKeyboard.instance;
    // dans le champ de recherche, une lettre reste une lettre
    if (champ.hasFocus && !h.isControlPressed && !h.isAltPressed && e.logicalKey != LogicalKeyboardKey.escape && !RegExp(r'^F\d+$').hasMatch(e.logicalKey.keyLabel)) return KeyEventResult.ignored;
    switch (gesteDe(depot, false, e)) {
      case Geste.bibliotheque: aller(Onglet.bibliotheque);
      case Geste.historique: aller(Onglet.historique);
      case Geste.parametres: aller(Onglet.reglages);
      case Geste.rechercher: aller(Onglet.recherche);
      case Geste.synchroniser: synchroniser();
      case Geste.retour: retour();
      case _: return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> synchroniser() async {
    setState(() => synchronise = true);
    await Future.wait([depot.relire(), Future<void>.delayed(const Duration(milliseconds: 500))]);
    if (mounted) setState(() => synchronise = false);
  }

  Future<List<String>> _choisir(bool dossier) async => await fenetre.invokeListMethod<String>('choisir', dossier) ?? const [];

  Future<void> ajouter() async {
    final l = await _choisir(false);
    if (l.isEmpty || !mounted) return;
    setState(() => occupe = true);
    final r = await depot.ajouter(l);
    if (!mounted) return;
    setState(() => occupe = false);
    final deja = l.length - r.ajoutes - r.rates;
    if (r.rates > 0 || deja > 0) {
      await dire(context, r.ajoutes == 0 ? 'Rien d’ajouté' : '${r.ajoutes} CBZ ${r.ajoutes > 1 ? 'ajoutés' : 'ajouté'}', [if (deja > 0) '$deja déjà là.', if (r.rates > 0) '${r.rates} n’ont pas pu être copiés. Vérifie la place libre.'].join(' '));
    }
  }

  Future<void> choisirDossier() async {
    final l = await _choisir(true);
    if (l.isNotEmpty) await depot.regler('cbz', l.first);
  }

  void menuSynchro(BuildContext c) => menu(c, titre: depot.erreur ?? (depot.derniereSynchro == null ? 'Pas encore synchronisé' : 'Dernière synchronisation : ${heure(depot.derniereSynchro!)}'), [
        choix('Synchroniser maintenant', depot.synchro ? synchroniser : null, icone: CupertinoIcons.arrow_2_circlepath),
        choix(depot.synchro ? 'Éteindre la synchronisation' : 'Allumer la synchronisation', () => depot.regler('synchro', !depot.synchro), icone: depot.synchro ? CupertinoIcons.xmark_circle : CupertinoIcons.cloud),
        choix('Paramètres', () => aller(Onglet.reglages), icone: CupertinoIcons.gear),
      ]);

  void menuPlus(BuildContext c) {
    final f = fiches[onglet], s = f == null ? null : depot.serie(f.$1, f.$2);
    if (s != null) return menuSerie(c, s);
    if (onglet == Onglet.historique) {
      menu(c, [
        choix('Effacer tout l’historique', depot.historique.isEmpty
            ? null
            : () async {
                final ok = await confirmer(context, 'Effacer tout l’historique ?', 'Tous les chapitres redeviennent non lus${depot.synchro ? ', aussi sur ton iPad et ton iPhone' : ''}. C’est définitif.', 'Effacer');
                if (ok) await depot.toutEffacer();
              }, icone: CupertinoIcons.trash, rouge: true),
      ]);
      return;
    }
    final tri = depot.reglage('tri', 'titre');
    menu(c, titre: 'Trier par', [
      for (final t in tris.entries) choix(t.value, () => depot.regler('tri', t.key), icone: t.key == tri ? CupertinoIcons.checkmark : null),
      choix('Ajouter des CBZ', ajouter, icone: CupertinoIcons.add),
    ]);
  }

  Widget page(Onglet o) => switch (o) {
        Onglet.bibliotheque => Bibliotheque(ouvrir: ouvrir, ajouter: ajouter),
        Onglet.historique => Historique(ouvrir: ouvrir),
        Onglet.reglages => Reglages(key: parametres, choisirDossier: choisirDossier),
        Onglet.recherche => Bibliotheque(ouvrir: ouvrir, ajouter: ajouter, recherche: recherche.text),
      };

  @override
  Widget build(BuildContext context) {
    final d = Chez.de(context), large = MediaQuery.sizeOf(context).width >= 820, f = fiches[onglet];
    return CupertinoPageScaffold(
      resizeToAvoidBottomInset: false,
      child: Listener(
        onPointerDown: (e) {
          if (e.buttons & kBackMouseButton != 0) retour();
        },
        child: Focus(
          focusNode: clavier,
          autofocus: true,
          onKeyEvent: touche,
          child: Stack(children: [
              for (final o in Onglet.values)
                if (vus.contains(o)) Positioned.fill(child: Offstage(offstage: o != onglet || f != null, child: TickerMode(enabled: o == onglet, child: KeyedSubtree(key: cles[o], child: page(o))))),
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  reverseDuration: Duration.zero,
                  child: f == null ? const SizedBox(key: ValueKey('rien')) : ColoredBox(key: ValueKey(f), color: context.fond, child: Fiche(f.$1, f.$2, liaison: () => ouvrirReglages(Rubrique.liaison))),
                ),
              ),
              if (onglet == Onglet.recherche && f == null)
                Positioned(
                  top: 72, left: 20, right: 20,
                  child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620), child: CupertinoSearchTextField(controller: recherche, focusNode: champ, placeholder: 'Rechercher une série', style: TextStyle(color: context.texte)))),
                ),
              Positioned(
                left: 16, top: 14,
                child: Row(children: [
                  if (f != null) Padding(padding: const EdgeInsets.only(right: 8), child: Verre(child: Rond(CupertinoIcons.chevron_back, 'Retour', (_) => retour()))),
                  Verre(
                    child: synchronise || occupe
                        ? const SizedBox(width: 44, child: CupertinoActivityIndicator())
                        : Rond(!d.synchro ? CupertinoIcons.xmark : d.erreur != null ? CupertinoIcons.exclamationmark_triangle : CupertinoIcons.cloud, 'Synchronisation', (c) => d.synchro ? synchroniser() : menuSynchro(c), long: menuSynchro),
                  ),
                ]),
              ),
              if (onglet != Onglet.reglages && (onglet != Onglet.recherche || f != null)) Positioned(right: 16, top: 14, child: Verre(child: Rond(CupertinoIcons.ellipsis, 'Plus', menuPlus))),
              Positioned(top: large ? 14 : null, bottom: large ? null : 16, left: 0, right: 0, child: Center(child: pilule())),
            ]),
        ),
      ),
    );
  }

  Widget pilule() => Verre(
        padding: const EdgeInsets.all(4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final o in Onglet.values)
            Semantics(
              button: true,
              selected: o == onglet,
              label: o.nom,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => aller(o),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    alignment: Alignment.center,
                    padding: EdgeInsets.symmetric(horizontal: o == Onglet.recherche ? 11 : 16),
                    decoration: BoxDecoration(color: o == onglet ? context.rempli : context.rempli.withValues(alpha: 0), borderRadius: BorderRadius.circular(18)),
                    child: o == Onglet.recherche
                        ? Icon(o.icone, size: 19, color: o == onglet ? context.accent : context.texte)
                        : Text(o.nom, style: TextStyle(fontWeight: FontWeight.w600, color: o == onglet ? context.accent : context.texte)),
                  ),
                ),
              ),
            ),
        ]),
      );
}
