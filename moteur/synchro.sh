#!/bin/bash
# Recopie le moteur de BulleFR, à une version précise.   usage : moteur/synchro.sh <dossier bullefr>
set -euo pipefail; S=$(cd "$1" && pwd); cd "$(dirname "$0")"
rm -rf bullefr; mkdir bullefr; git -C "$S" archive HEAD | tar xf - -C bullefr
cd bullefr; rm -rf BulleFR.ipa installer ios .github rsrc_windows_amd64.syso app.ico app.rc README.md build.sh dist.sh icon.png .gitignore
git -C "$S" log -1 --format='BulleFR %H du %cs : %s' > VERSION; cat VERSION
