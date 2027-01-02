// Fenêtre de réglages posée sur l'app, comme sur l'iPad, et ses morceaux : lignes qui s'ouvrent, champs, chargement.
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../coeur/traduction.dart';
import 'allure.dart';

const _fenetre = MethodChannel('yomibulle/fenetre');

/// Fenêtre de Windows : « cbz », « dossier », « convertir » ou « police ». Vide : annulé.
Future<List<String>> choisirFichiers(String quoi) async => await _fenetre.invokeListMethod<String>('choisir', quoi) ?? const [];

void ouvrirSite(String site) => Process.run('rundll32', ['url.dll,FileProtocolHandler', 'https://$site']).ignore();

Future<void> panneau(BuildContext context, String titre, Widget contenu) => showGeneralDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: 'Fermer $titre',
      barrierColor: const Color(0x66000000),
      transitionDuration: const Duration(milliseconds: 160),
      transitionBuilder: (_, a, _, c) => FadeTransition(opacity: a, child: c),
      pageBuilder: (c, _, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680, maxHeight: 820),
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.fond, borderRadius: BorderRadius.circular(16), border: Border.all(color: c.trait, width: .7)),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  SizedBox(
                    height: 54,
                    child: Row(children: [
                      const SizedBox(width: 64),
                      Expanded(child: Text(titre, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                      SizedBox(width: 64, child: CupertinoButton(padding: EdgeInsets.zero, onPressed: () => Navigator.pop(c), child: Text('OK', style: TextStyle(fontWeight: FontWeight.w600, color: c.accent)))),
                    ]),
                  ),
                  Container(height: .7, color: c.trait),
                  Flexible(child: _Defile(contenu)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );

class _Defile extends StatefulWidget {
  const _Defile(this.contenu);
  final Widget contenu;
  @override
  State<_Defile> createState() => _DefileState();
}

class _DefileState extends State<_Defile> {
  final c = ScrollController();
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Molette(
        controller: c,
        child: SingleChildScrollView(controller: c, physics: const SansAttente(), padding: const EdgeInsets.fromLTRB(20, 20, 20, 6), child: widget.contenu),
      );
}

/// Ligne qui ouvre un autre écran.
Widget lien(BuildContext context, String nom, VoidCallback? action, {String detail = '', IconData? icone}) => Survol(
      action: action,
      child: Container(
        constraints: const BoxConstraints(minHeight: 50),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          if (icone != null) Padding(padding: const EdgeInsets.only(right: 12), child: Icon(icone, size: 19, color: context.accent)),
          Expanded(child: Text(nom, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (detail.isNotEmpty) Text(detail, style: TextStyle(color: context.gris)),
          const SizedBox(width: 8),
          Icon(CupertinoIcons.chevron_forward, size: 16, color: context.gris),
        ]),
      ),
    );

/// Ligne qui fait quelque chose tout de suite.
Widget geste(BuildContext context, String nom, VoidCallback? action, {IconData? icone, bool rouge = false}) {
  final c = action == null ? context.gris : rouge ? CupertinoColors.systemRed.resolveFrom(context) : context.accent;
  return Survol(
    action: action,
    child: Container(
      constraints: const BoxConstraints(minHeight: 50),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(children: [
        if (icone != null) Padding(padding: const EdgeInsets.only(right: 10), child: Icon(icone, size: 18, color: c)),
        Expanded(child: Text(nom, style: TextStyle(color: c))),
      ]),
    ),
  );
}

Widget champ(BuildContext context, TextEditingController c, String vide, {ValueChanged<String>? change, ValueChanged<String>? fini, bool cache = false, TextAlign cote = TextAlign.left}) => CupertinoTextField(
      controller: c,
      placeholder: vide,
      onChanged: change,
      onSubmitted: fini,
      obscureText: cache,
      autocorrect: false,
      enableSuggestions: false,
      textAlign: cote,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: context.rempli, borderRadius: BorderRadius.circular(8)),
    );

/// Retirer une ligne.
Widget oter(BuildContext context, String nom, VoidCallback a) => Semantics(
      label: nom,
      button: true,
      child: CupertinoButton(padding: EdgeInsets.zero, minimumSize: const Size(40, 44), onPressed: a, child: Icon(CupertinoIcons.minus_circle, size: 19, color: CupertinoColors.systemRed.resolveFrom(context))),
    );

Widget rouge(BuildContext context, String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 18), child: Text(t, style: TextStyle(color: CupertinoColors.systemRed.resolveFrom(context))));

/// Ce que le moteur a répondu, avec l'attente et l'erreur. Une lecture ratée ne montre jamais un écran vide à remplir.
mixin Charge<T extends StatefulWidget> on State<T> {
  bool pret = false;
  String? souci;

  Future<void> lire();

  Future<void> charger() async {
    if (souci != null) setState(() => souci = null);
    try {
      await lire();
      pret = true;
    } catch (e) {
      souci = raison(e);
    }
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    charger();
  }

  Widget attente(BuildContext context) => souci == null
      ? const Padding(padding: EdgeInsets.all(40), child: Center(child: CupertinoActivityIndicator()))
      : Column(children: [rouge(context, souci!), CupertinoButton(onPressed: charger, child: Text('Réessayer', style: TextStyle(color: context.accent)))]);
}
