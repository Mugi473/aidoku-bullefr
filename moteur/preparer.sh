#!/bin/bash
# Assemble le moteur : BulleFR, plus le pont vers le lecteur, le tout compressé dans dist/
set -euo pipefail; cd "$(dirname "$0")/bullefr"; rm -rf dist; mkdir -p dist
(cd web && find . -type f ! -name '*.ttf') | while read -r f; do mkdir -p "dist/$(dirname "$f")"
  case "$f" in ./app.mjs) cat "web/$f" ../pont.mjs;; ./style.css) cat "web/$f" ../pont.css;; *) cat "web/$f";; esac | gzip -9 -n > "dist/$f.gz"; done
