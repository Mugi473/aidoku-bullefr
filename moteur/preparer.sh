#!/bin/bash
# Assemble le moteur de l'iPad et de l'iPhone à partir de celui du PC (dossier pc) : même code, plus le pont vers le lecteur.
# Le résultat, moteur/bullefr, n'est jamais modifié à la main ni gardé dans le dépôt.
set -euo pipefail; cd "$(dirname "$0")"; P=../pc; D=bullefr; rm -rf $D; mkdir -p $D/dist
cp $P/*.go $P/go.mod $P/go.sum $D/
(cd $P/web && find . -type f ! -name '*.ttf' ! -name relais.mjs ! -name lecture.mjs ! -name atelier.mjs ! -name 'ort.webgpu*' ! -name '*asyncify*') | while read -r f; do mkdir -p "$D/dist/$(dirname "$f")"
  case "$f" in ./app.mjs) cat "$P/web/$f" pont.mjs;; ./style.css) cat "$P/web/$f" pont.css;; *) cat "$P/web/$f";; esac | gzip -9 -n > "$D/dist/$f.gz"; done
