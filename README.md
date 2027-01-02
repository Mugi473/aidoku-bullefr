# Yomibulle

Lecteur de mangas, comics et webtoons qui traduit les bulles de l'anglais vers le français, sur iPad, iPhone et PC Windows.

Projet personnel et non officiel, dérivé d'[Aidoku](https://github.com/Aidoku/Aidoku) de Skittyblock et de ses contributeurs. Il n'est ni fait ni soutenu par l'équipe d'Aidoku.

L'app est livrée vide : aucune source, aucun manga, aucune clé.

## Ce que fait l'app

- **Traduction des bulles** sur la page, pendant la lecture ou à l'avance, avec une police de BD et la correction à la main.
- **Traducteurs au choix** : hors ligne, IA d'Apple, Gemma sur l'appareil ou sur ton PC, DeepL, Gemini, ChatGPT, Claude.
- **Mode qualité** quand on ne lit pas : mémoire de l'histoire, relecture du chapitre, lexique et personnages.
- **Lecture** : double page, page qui se tourne, défilement, webtoon, filtres, barre au choix.
- **Bibliothèque** : catégories, calendrier des sorties, suivi, téléchargements, import d'une sauvegarde Tachimanga.
- **Synchronisation** entre appareils par un dossier iCloud Drive, ou par le PC à la maison.

## Yomibulle PC

Le PC relié à l'iPad ou à l'iPhone :

- lit tes CBZ, et les traduit avec Gemma, sur son GPU ;
- finit seul les chapitres demandés à l'avance, même quand l'app est fermée ;
- garde toutes les pages traduites, et passe l'avance de lecture et la bibliothèque d'un appareil à l'autre.

## Installer

**iPad et iPhone.** Il n'y a pas d'app toute prête sur l'App Store. L'IPA se fabrique avec le flux « IPA iPad et iPhone » de l'onglet Actions, puis se signe avec son propre compte Apple, par exemple avec [Sideloadly](https://sideloadly.io) ou [AltStore](https://altstore.io). iOS 17 au minimum, iOS 26 pour continuer app fermée.

**PC Windows.** Windows 11, et [Ollama](https://ollama.com) pour Gemma. L'installateur demande Go, Flutter, les outils C++ de Microsoft et NSIS.

```sh
cd app && bash fabriquer.sh
cd ../pc/installer && makensis -DVERSION=1.6.0 -DOUT=Yomibulle.exe yomibulle.nsi
```

## Où est quoi

| Dossier | Contenu |
| --- | --- |
| `Aidoku/` | L'app iPad et iPhone. Le code propre à Yomibulle est dans `Aidoku/BulleFR/` |
| `app/` | L'application Windows |
| `pc/` | La liaison avec les appareils, et le moteur de traduction commun à toutes les versions |
| `moteur/` | Ce qui relie ce moteur à l'app iPad et iPhone |
| `essais/` | Essais automatiques dans les simulateurs |

## Vie privée

Hors ligne ou avec Gemma, rien ne quitte tes appareils. Avec un service en ligne, seul le texte des bulles est envoyé, jamais les images. Les clés restent chiffrées sur l'appareil.

## Licence et remerciements

Yomibulle est sous licence [GPL-3.0](LICENSE), comme Aidoku. Les traductions de l'interface d'Aidoku sont sous Apache-2.0.

Merci à [Aidoku](https://github.com/Aidoku/Aidoku), et aux projets libres dont le moteur se sert : [comic-text-detector](https://github.com/dmMaze/comic-text-detector), [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR), [Bergamot](https://github.com/browsermt/bergamot-translator) et les modèles de Mozilla, [llama.cpp](https://github.com/ggml-org/llama.cpp).
