#!/bin/bash
# Fabrique l'application Windows avec son moteur de traduction à côté (dossier moteur). À lancer dans Git Bash.
set -e
cd "$(dirname "$0")"
FLUTTER=${FLUTTER:-$(command -v flutter || echo "$USERPROFILE/dev/flutter/bin/flutter.bat")}
"$FLUTTER" build windows --release
R=$PWD/build/windows/x64/runner/Release; mkdir -p "$R/moteur"
cd ../pc && bash dist.sh
CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -H windowsgui" -o "$R/moteur/Yomibulle.exe" .
# bibliothèques C++ de Microsoft : absentes d'un Windows neuf
C=$(ls -d "/c/Program Files (x86)/Microsoft Visual Studio/2022/"*/VC/Redist/MSVC/14*/x64/Microsoft.VC143.CRT 2>/dev/null | sort -V | tail -1)
cp "$C"/{msvcp140,vcruntime140,vcruntime140_1}.dll "$R/"
echo "Prêt : $R"
