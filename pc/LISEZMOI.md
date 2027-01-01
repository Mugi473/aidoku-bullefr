# Yomibulle PC

Le moteur de traduction commun à toutes les versions, et l'app Windows. L'app s'appelait BulleFR ; son dossier de données garde ce nom (`%LOCALAPPDATA%\BulleFR`), pour que rien ne se perde à la mise à jour.

- Programme : `bash build.sh`
- Installateur : `cd installer && makensis -DVERSION=x.y.z -DOUT=<fichier> yomibulle.nsi`

L'app iPad et iPhone part de ce même code : `moteur/preparer.sh` en tire sa version à chaque fabrication.

`web/relais.mjs` est la page cachée qui traduit seule les chapitres envoyés par l'iPad et l'iPhone. `envois.go` garde cette file et passe la synchro d'un appareil à l'autre.
