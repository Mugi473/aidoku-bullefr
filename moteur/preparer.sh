#!/bin/bash
# Assemble le moteur : BulleFR, nos correctifs et le pont vers le lecteur, le tout compressé dans dist/
set -euo pipefail; cd "$(dirname "$0")/bullefr"; rm -rf dist ../.web; mkdir -p dist; cp -R web ../.web
for c in ../correctifs/*.patch; do patch -s -p1 -d ../.web < "$c"; done
(cd ../.web && find . -type f ! -name '*.ttf' ! -name '*.orig') | while read -r f; do mkdir -p "dist/$(dirname "$f")"
  case "$f" in ./app.mjs) cat "../.web/$f" ../pont.mjs;; ./style.css) cat "../.web/$f" ../pont.css;; *) cat "../.web/$f";; esac | gzip -9 -n > "dist/$f.gz"; done
rm -rf ../.web
