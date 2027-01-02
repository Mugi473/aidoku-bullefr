# Yomibulle : guide pour reprendre le code

Lecteur de mangas, comics et webtoons dérivé d'Aidoku, qui traduit les bulles de l'anglais vers le français. Une seule app sur iPad, iPhone, PC Windows, puis Android. Interface, code et commits en français, ton simple, tutoiement dans l'app.

Dépôt **public**, GPL 3 : jamais de clé, de mot de passe ni de donnée personnelle dedans. L'app est livrée vide : aucune source ni sauvegarde fournie.

## Règles du produit

- **Lecture = vitesse d'abord.** Hors lecture = qualité d'abord. Rien de ce qui est rapide aujourd'hui ne doit ralentir.
- **Même interface et mêmes fonctions partout.** Les tailles s'adaptent à l'écran ; onglets, noms, icônes et place des réglages ne changent pas.
- Un onglet pas encore prêt n'est pas affiché.
- Aucune source pirate fournie, cherchée ou réparée. Pas de contournement de DRM.
- L'app s'appelle « Yomibulle » partout, sans « PC ».
- Numéros : gauche = très grosse version, milieu = nouvelles fonctions, droite = corrections. Le même sur toutes les plateformes.
- À chaque version : regarder les nouveautés d'Aidoku (`git fetch https://github.com/Aidoku/Aidoku.git main`) et reprendre l'utile.

## Où est quoi

| Chemin | Rôle |
| --- | --- |
| `Aidoku/BulleFR/` | Tout le code iOS propre à Yomibulle. Chaque fichier dit son rôle en tête |
| `Aidoku/` (reste) | Aidoku, modifié le moins possible |
| `pc/` | Programme Windows (Go) et moteur commun (`pc/web`) |
| `pc/web/app.mjs` | Moteur : réglages, traduction, rendu des bulles. Encore mêlé aux écrans hérités de BulleFR |
| `pc/web/vision.worker.mjs` | Trouver les bulles et lire le texte |
| `pc/web/ipad.mjs` | Fenêtre du PC à l'allure de l'iPad (1.5) |
| `app/` | Vraie application Windows (Flutter, 1.6). `lib/coeur` : synchro, CBZ, séries. `lib/ecrans` : onglets, fiche et lecteur (`lecteur_pages` : mangas et comics, `lecteur_bande` : webtoons). `test/` : essais |
| `moteur/pont.mjs` | `window.lecteur` : l'API du moteur, ajoutée à la fin de `app.mjs` |
| `pc/moteur_cache.go`, `pc/moteur_windows.go` | Moteur sans navigateur (1.6) : `--service` sert l'application, `--moteur` porte la page cachée dans un WebView2 |
| `pc/web/relais.mjs` | Page cachée : app.mjs + pont.mjs + file des chapitres reçus |
| `pc/lecture.go`, `pc/web/lecture.mjs` | Traduction pendant la lecture (1.6) : le Go choisit l'ordre des pages et garde les images finies dans `pages`, la page cachée lit, traduit et dessine |
| `app/lib/coeur/traduction.dart`, `app/lib/ecrans/traducteur.dart` | Côté application : dialogue avec le moteur, bouton, suivi et réglages |
| `pc/reserve.go` | Réserve de pages traduites : celles du PC (`pages`) et celles des appareils (`relais/pages`), proposées ensemble. Carnet `pages.jsonl` : série et chapitre de chaque page |
| `pc/liaison.go`, `app/lib/ecrans/liaison.dart`, `app/lib/ecrans/gardees.dart` | Liaison dans l'application Windows : port, chapitres reçus, QR code, pages gardées par série |
| `Aidoku/BulleFR/PageExchange.swift` | iPad et iPhone : échange de toutes les pages avec le PC dès qu'il répond, et ménage de l'iPhone |
| `pc/atelier.go`, `pc/web/atelier.mjs` | Ce que l'application demande hors lecture : modèles, polices, conversion en CBZ, envoi de CBZ |
| `app/lib/ecrans/panneau.dart` | Fenêtre de réglages et ses lignes. `cles.dart` : clés, style, dépense, IA sur ce PC. `serie_reglages.dart` : lexique, personnages, polices. `convertir.dart` : PDF, CBR, EPUB… en CBZ |
| `app/lib/coeur/raccourcis.dart` | Raccourcis clavier, modifiables dans les Paramètres |
| `Aidoku/BulleFR/SettingsSplit.swift`, `app/lib/ecrans/reglages.dart` | Paramètres en deux colonnes sur iPad et PC, menu à gauche ; une seule colonne sur iPhone et en petite fenêtre |
| `moteur/preparer.sh` | Tire `moteur/bullefr` (ignoré par git) de `pc/` pour iOS |
| `essais/` | Essai automatique dans les simulateurs |

## Moteur

Petit serveur Go local + page web. Sur iOS, le serveur est une bibliothèque C (`moteur/module`, `moteur/ios.sh`) et la page une WKWebView invisible. Sur PC, une fenêtre Chrome ou Edge (`--app`).

Fonctions de `window.lecteur` : `lire` (image → bulles), `traduireLot` (plusieurs pages en une demande), `rendre` (image finie), `finir` (relecture et résumé), `appliquer` (changer des répliques), `signatures`, `contexte`, `retenir`, `reglage`.

Une **signature** résume traducteur, style, lexique, personnages et mode rapide. Une page gardée porte `hash-signature.jpg` et son `.json` (bulles) ; changer un réglage change la signature, donc la page est refaite. Ne pas la modifier sans raison : toutes les pages déjà faites seraient perdues.

En webtoon (`mode: 'w'`), une bulle peut être à cheval sur deux images : les images voisines sont nécessaires.

Couleur du thème : `ThemeColor.swift` (iOS, remplace `Color.accentColor` dans toute l'app) et `app/lib/ecrans/couleur.dart` (PC). Garder la même palette et la même règle de lisibilité des deux côtés ; jamais de rose écrit en dur.

## Liaison PC et appareils

- `pc/link.go` : port 8318, AES-256-GCM, appareil relié par QR code. Demandes : `bonjour`, `traduire`, `aide`, `envoi`, `relais`. `bonjour` renvoie `sait` : ce que cette version du PC connaît. Toujours garder la compatibilité avec une app plus ancienne.
- `pc/envois.go` : file des chapitres envoyés, sur disque, `envois/<appareil>/<chapitre>/`. Côté iOS : `PCQueue.swift`.
- Relais de synchro : dossiers `relais/synchro` et `relais/pages`. Côté iOS : `HomeRelay.swift`.
- `pc/travail.go` : le PC ne reste éveillé que pendant une traduction.
- Synchro : chaque appareil écrit ses fichiers (`avance-`, `bibliotheque-`, `marques-` + son identifiant) et lit ceux des autres, le plus récent gagne. Pages partagées : `hash-signature-rang-appareil`.
- Le fichier de synchro du PC ne contient que les changements faits sur le PC. Une série présente seulement sur le PC n'est pas annoncée aux autres. Un CBZ resté dans iCloud n'est jamais lu sans le dire : cela le téléchargerait.
- Données Windows : `%LOCALAPPDATA%\BulleFR`. Ce nom reste, sinon les données de l'utilisateur seraient perdues. Exports : `Documents\BulleFR`.

## Fabriquer

- Installateur PC : `cd app && bash fabriquer.sh`, puis `cd ../pc/installer && makensis -DVERSION=x.y.z -DOUT=<fichier> yomibulle.nsi`. `-DCLE=YomibulleEssai` : installateur d'essai, qui ne touche ni le registre ni les raccourcis du vrai. `bash dist.sh` dans `pc` d'abord si Go se plaint de `dist`.
- Icône et version du .exe : `app.rc` → `rsrc_windows_amd64.syso` (windres).
- Application Windows : `cd app && flutter test && bash fabriquer.sh` (l'app et son moteur, dans `moteur/`). Pas de module Flutter avec du code natif : il faudrait le mode développeur de Windows. Ce code va dans `windows/runner`.
- iPad et iPhone : flux GitHub « IPA iPad et iPhone » (`.github/workflows/ipa.yml`), il faut un Mac. Environ 65 min en complet. Résultat dans la branche `livraison`. L'IPA n'est pas signé.
- Un fichier `essais/vite` ou `essais/pc` dans le dépôt raccourcit l'essai (version en cours, ou liaison PC seule).
- Numéro iOS : `MARKETING_VERSION` du projet Xcode. `YomibulleVersion.aidoku` garde le numéro d'Aidoku, que les sources comparent.

## Essayer

- PC sans vrai Gemma : `essais/faux_ollama.py` (port 9913) et `BULLEFR_TEST_API=http://127.0.0.1:9913`. Aussi : `BULLEFR_TEST_TOKEN`, `BULLEFR_TEST_BROWSER`, `BULLEFR_TEST_LIB` (hors Windows).
- Jouer l'appareil mobile sur un ordinateur : `BULLEFR_MOBILE=1`, `BULLEFR_DATA`, `BULLEFR_DOCS`, avec le programme de `moteur/bullefr` (pont compris).

- Application Windows toute seule : `YOMIBULLE_ESSAI=<dossier>` photographie les écrans et mesure la fluidité. Toujours avec `BULLEFR_DATA` et `YOMIBULLE_DRIVE` vers des copies, sinon l'essai écrit dans la vraie synchro. `YOMIBULLE_ESSAI_LECTEUR="Série A|Série B"` lit ces séries à la place.

- Fenêtres de réglages et conversion : `YOMIBULLE_ESSAI_FENETRES=<dossier à convertir>`, toujours sur des copies.
- Traduction pendant la lecture, avec le vrai Gemma : ajouter `YOMIBULLE_ESSAI_TRADUIRE="Série"`. La version Windows du moteur ignore `BULLEFR_TEST_API`.

## Pièges connus

- Lecteur Windows : pendant la lecture (`enLecture`), rien n'est relu ni recompté. Les pages sont décodées à la taille montrée, hors de l'écran, et seules les voisines restent en mémoire (`tampon.dart`).
- Feuilletage rapide : tant que les pages défilent, le moteur ne lit ni ne traduit rien de neuf ; à l'arrêt, la page affichée passe avant tout (`feuillette`, `choisir`, `ceder` dans `pc/lecture.go`).
- Effacer le texte (`erase` dans `vision.worker.mjs`) est un calcul du CPU, exécuté avec la lecture du texte : toute lenteur là retarde les pages. Seules les bulles gardées sont effacées, sauf sur iOS où la puce lit pendant ce temps.
- Mémoire : `YOMIBULLE_ESSAI_MEMOIRE="Série"` joue une longue lecture. Au-dessus de 600 Mo, l'application le note dans `app/memoire.txt` des données locales.
- Page cachée sous Windows : fenêtre montrée hors de l'écran, pas masquée. Masquée, ses minuteries ne passent plus qu'une fois par seconde.
- `YOMIBULLE_SEUL=1` : moteur pour la lecture seulement, sans liaison (port 8318) ni file des envois.
- Application Windows : deux pages cachées, une pour la lecture (lancée à la première demande), une pour les chapitres reçus (lancée s'il y en a, et seulement si ce moteur tient le port 8318 : ce port évite que deux Yomibulle fassent le même chapitre). La lecture passe devant : les demandes marquées `X-Envois` sont coupées et reprises (`interrompu`).
- Fenêtre fermée : le chapitre reçu en cours se termine, 10 minutes au plus sans avancée.
- `BULLEFR_TEST_PORT` : autre port pour la liaison, ouvert à ce PC seulement. Évite la question du pare-feu pendant les essais.
- Liste des pages du PC : `dep` demande la suite seulement ; si `g` change, des pages ont été retirées et toute la liste est à relire.
- Serveur local sous Windows : garder les connexions ouvertes. Avec `Connection: close`, une réponse sur dix environ est coupée.
- Chercher les bulles sur le GPU donne de petits accrocs au défilement (1 image sur 100 à 27 ms) ; Gemma, non.
- Détection des bulles sur le GPU (WebGPU), CPU en secours. Ces fichiers ne vont pas dans la version iOS, qui a sa propre puce.
- La police reconnue peut changer d'un passage à l'autre : chaque ouvrier retient le lettrage de la série de son côté.
- Swift 5, iOS 17 minimum, Xcode 27. Pas d'`await` dans `&&` ou `||`. Une expression `switch` ne peut pas être passée en argument.
- iOS arrête une tâche en arrière-plan sans avancée pendant environ 30 s, ou si l'app chauffe. Ne pas chercher à contourner : c'est le PC qui finit seul.
- iCloud : un fichier écrit n'est pas un fichier envoyé. Les pages partagées partent par petits lots, après les fichiers de synchro.
- Juste après un changement de réglage, `TranslationEngine.known` est vide : le relire avant de décider si un traducteur est payant.
- L'installateur garde la clé de registre et le dossier d'installation « BulleFR ».
- Sur les machines de GitHub, Chrome rate parfois son premier lancement : ce n'est pas un défaut de l'app.
