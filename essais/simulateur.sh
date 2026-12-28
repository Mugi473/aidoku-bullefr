#!/bin/bash
# Installe l'app dans un simulateur, ouvre un CBZ et récupère le résultat
set -uo pipefail; cd "$(dirname "$0")/.."; APP=$1; ID=fr.bullefr.aidoku; mkdir -p out/essais
RT=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['isAvailable'] and x['platform']=='iOS'];print(sorted(r,key=lambda x:[int(v) for v in x['version'].split('.')])[-1]['identifier'])")
ok=0
one() { local nom=$1 T D C; shift
  for m in "$@"; do T=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys,re;l=[x['identifier'] for x in json.load(sys.stdin)['devicetypes'] if re.search(sys.argv[1],x['name'])];print(l[-1] if l else '')" "$m"); [ -n "$T" ] && D=$(xcrun simctl create "essai-$nom" "$T" "$RT") && break; done
  [ -n "${D:-}" ] || { echo "$nom : aucun simulateur"; ok=1; return; }; echo "$nom : $T sur $RT"
  xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" >/dev/null; xcrun simctl install "$D" "$APP" || { ok=1; return; }
  C=$(xcrun simctl get_app_container "$D" $ID data); mkdir -p "$C/Documents/Local/Essai"; cp "essais/Essai 001.cbz" "$C/Documents/Local/Essai/"
  SIMCTL_CHILD_AIDOKU_FR_TEST=1 xcrun simctl launch "$D" $ID
  for _ in $(seq 1 60); do sleep 3; [ -f "$C/Documents/test.json" ] && break; done
  xcrun simctl io "$D" screenshot "out/essais/$nom.png" >/dev/null 2>&1; cat "$C/Documents/test.json" | tee "out/essais/$nom.json"; echo
  python3 -c "import json,sys;d=json.load(open(sys.argv[1]));sys.exit(not(d.get('pages')==3 and d.get('lecteur')))" "out/essais/$nom.json" || ok=1
  xcrun simctl shutdown "$D"; }
one iphone '^iPhone 14 Pro$' '^iPhone .* Pro$'
one ipad '^iPad Pro .12.9-inch. .5th' '^iPad Pro .*(12.9|13)-inch'
cp ~/Library/Logs/DiagnosticReports/Aidoku* out/essais/ 2>/dev/null; exit $ok
