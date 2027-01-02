#!/bin/bash
# Compresse l'interface et les modèles, embarqués ensuite dans le programme. relais.html : la même page, avec le pont et la file des chapitres reçus.
set -e; cd "$(dirname "$0")"; rm -rf dist; mkdir -p dist
(cd web && find . -type f ! -name '*.ttf' ! -name relais.mjs ! -name lecture.mjs ! -name atelier.mjs) | while read f; do mkdir -p "dist/$(dirname "$f")"; gzip -9 -n -c "web/$f" > "dist/$f.gz"; done
cat web/app.mjs ../moteur/pont.mjs web/relais.mjs web/atelier.mjs web/lecture.mjs | gzip -9 -n > dist/relais.mjs.gz
sed 's#src="app.mjs"#src="relais.mjs"#' web/index.html | gzip -9 -n > dist/relais.html.gz
