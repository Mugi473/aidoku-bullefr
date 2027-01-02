#!/bin/bash
# Installe l'app dans un simulateur, traduit un CBZ, relie un faux PC et récupère le résultat
set -uo pipefail; cd "$(dirname "$0")/.."; [ -f essais/vite ] && VITE=1; [ -f essais/pc ] && SEUL=1; APP=$1; ID=fr.bullefr.aidoku; R=$PWD; mkdir -p out/essais /tmp/pc/Documents; ok=0
(cd pc && bash dist.sh && CGO_ENABLED=0 go build -o "$R/out/pc" .); python3 essais/faux_ollama.py & O=$!
CHROME=${CHROME:-$(ls -d "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" 2>/dev/null)}
# la fenêtre du PC : sans elle, personne ne traduit les chapitres envoyés
[ -n "$CHROME" ] || { (cd /tmp && npx -y playwright@latest install chromium >/tmp/pc/playwright.log 2>&1); CHROME=$(find ~/Library/Caches/ms-playwright -type f \( -name 'Google Chrome for Testing' -o -name Chromium -o -name 'headless_shell' -o -name chrome-headless-shell \) | head -1); }
echo "navigateur du PC : ${CHROME:-aucun}"
pc() { rm -f out/pc.url; HOME=/tmp/pc BULLEFR_TEST_API=http://127.0.0.1:9913 out/pc > out/pc.url & P=$!; for _ in $(seq 1 30); do [ -s out/pc.url ] && break; sleep 1; done; sleep 2; U=$(head -1 out/pc.url); curl -sN "${U%%/\?*}/api/alive?t=${U##*=}" >/dev/null & A=$!; navigateur; }
lance() { "$CHROME" --headless=new --no-first-run --disable-gpu --use-mock-keychain --enable-logging=stderr --user-data-dir=/tmp/pc/chrome --remote-debugging-port=9222 "$U" >/tmp/pc/chrome.log 2>&1 & G=$!; }
navigateur() { lance
  # au premier lancement, le réseau de Chrome tombe parfois juste avant d'ouvrir la page : on la rouvre
  for n in 1 2 3 4; do sleep 15; curl -s "http://127.0.0.1:9222/json" > /tmp/pc/onglets.log; grep -q '"title": "Yomibulle"' /tmp/pc/onglets.log && { echo "page du PC ouverte"; return; }; echo "navigateur du PC relancé"; kill $G; sleep 3; rm -rf /tmp/pc/chrome; lance; done; }
code() { curl -s -X POST -H "X-Token: ${U##*=}" "${U%%/\?*}/api/link" | python3 -c "import json,sys;print(json.load(sys.stdin).get('code',''))"; }
one() { local nom=$1 T RT D C; shift
  read -r T RT < <(python3 essais/choix.py "$@"); [ -n "${T:-}" ] && D=$(xcrun simctl create "essai-$nom" "$T" "$RT")
  [ -n "${D:-}" ] || { echo "$nom : aucun simulateur"; ok=1; return; }; echo "$nom : $T sur $RT"
  xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" >/dev/null; xcrun simctl install "$D" "$APP" || { ok=1; return; }
  C=$(xcrun simctl get_app_container "$D" $ID data); mkdir -p "$C/Documents/Local/Essai" "$C/Documents/Local/Webtoon"; cp "essais/Essai 001.cbz" "$C/Documents/Local/Essai/"; cp "essais/Webtoon 001.cbz" "$C/Documents/Local/Webtoon/"; python3 essais/fausse_sauvegarde.py "$C/Documents/essai.tmb"; cp -R essais/Confort "$C/Documents/Confort"; cp -R essais/Livres "$C/Documents/Livres"
  pc; env SIMCTL_CHILD_AIDOKU_FR_CODE="$(code)" SIMCTL_CHILD_AIDOKU_FR_TEST=1 ${VITE:+SIMCTL_CHILD_AIDOKU_FR_VITE=1} ${SEUL:+SIMCTL_CHILD_AIDOKU_FR_PC=1} SIMCTL_CHILD_AIDOKU_FR_MODELE=https://huggingface.co/ggml-org/gemma-3-270m-it-GGUF/resolve/main/gemma-3-270m-it-Q8_0.gguf xcrun simctl launch "$D" $ID
  for _ in $(seq 1 660); do sleep 2; [ -f "$C/Documents/echantillon" ] && { rm "$C/Documents/echantillon"; N=$((${N:-0}+1)); sample "$(pgrep -x Aidoku | head -1)" 7 -file "out/essais/$nom-echantillon-$N.txt" >/dev/null 2>&1 & }
    [ -f "$C/Documents/test.json" ] && break
    [ -f "$C/Documents/couper-le-pc" ] && { kill $G $A $P; sleep 1; rm "$C/Documents/couper-le-pc"; }; done
  curl -s "http://127.0.0.1:9222/json" > "out/essais/$nom-onglets.txt"; curl -s -H "X-Token: ${U##*=}" "${U%%/\?*}/api/envois" > "out/essais/$nom-envois.txt"
  kill $G $A $P 2>/dev/null; xcrun simctl io "$D" screenshot "out/essais/$nom.png" >/dev/null 2>&1
  for f in "$C"/Documents/vue-*.jpg; do [ -f "$f" ] && cp "$f" "out/essais/$nom-$(basename "$f")"; done
  cat "$C/Documents/test.json" 2>/dev/null > "out/essais/$nom.json" || cp "$C/Documents/encours.json" "out/essais/$nom.json"; cat "out/essais/$nom.json"; echo
  python3 -c "
import json,sys;d=json.load(open(sys.argv[1]));m=[k for k in(('pc-seul','etat-pc','relais-pc') if d.get('essai-pc') else ('ordre','icloud-coince','fiche-boutons','couleur','etat-pc','natif','avance','webtoon','avance-reprise','couture','textes','export','conversion','ajout','entourer','lecteur','traduite','suivantes','reprise','dialogues','corrections','gardee','rouvert','refaite','barre','gemma','pc-seul','relais-pc','versions','versions-chapitre','effacer','panne','secours','icones','lignes','modele','modele-page','modele-efface','nuage','nuage-synchro','nuage-lecture','nuage-place','nuage-relu','nuage-fichiers','nuage-bibliotheque','bibliotheque-regles','relais','relais-message','suivant','partage','partage-repris','avance-separee','avance-gardee','categories','onglets','marque-pages','telechargements','mises-a-jour','import-lu','import','import-double','import-relie','import-partage','import-recu','tags','livre','suivi-groupe','histoire','relecture','qualite','relecture-main','fiche','non-lus','format-manga','ecran-allume','double-page','double-page-coupee','enchaine','enchaine-retour','format-webtoon','barre-verticale','format-comics','ecran-libere','onglets-app','barre-perso','barre-suivant','barre-precedent','barres-cachees','barres-visibles','chapitre-entier','suivi','pages-seules','pages-arret','maj','maj-arret','recherche','sources-toutes','cbr','epub','roman','livres-chapitres','rythme','meme-titre','calendrier','calendrier-visible','temoin-visible','recherche-relancee','recherche-masquee','stockage','bande-droite','bande-droite-barre','bande-gauche','bande-gauche-barre','bande-traduite','fini')) if not d.get(k)]
print('manque :',m) if m else print('tout est bon');sys.exit(bool(m))" "out/essais/$nom.json" || { ok=1; xcrun simctl spawn "$D" log show --last 8m --predicate 'process == "Aidoku"' 2>/dev/null | grep -iE "Traduction :|error|fault|crash" | tail -40 > "out/essais/$nom.log"; }
  vm_stat | head -4 > "out/essais/$nom-memoire.txt"; xcrun simctl shutdown "$D"; xcrun simctl delete "$D"; }
[[ "${2:-tous}" = iphone ]] || one ipad '^iPad Pro .12.9-inch. .5th' '^iPad Pro .*(12.9|13)-inch'
[[ "${2:-tous}" = ipad ]] || one iphone '^iPhone 14 Pro$' '^iPhone .* Pro$'
kill $O; cp /tmp/pc/*.log out/essais/ 2>/dev/null; cp ~/Library/Logs/DiagnosticReports/{Aidoku,com.apple.WebKit,Jetsam}* out/essais/ 2>/dev/null
for f in out/essais/Aidoku*.ips; do [ -f "$f" ] && { echo "plantage : $f"; python3 - "$f" <<'P' || head -c 3000 "$f"
import json,sys
d=json.loads(open(sys.argv[1]).read().split("\n",1)[1]);print(d.get("exception"),d.get("termination"),d.get("asi"))
t=d["threads"][d.get("faultingThread",0)]
for x in t["frames"][:18]:print(" ",d["usedImages"][x["imageIndex"]].get("name"),x.get("symbol"),x.get("sourceFile"),x.get("sourceLine"))
P
}; done
exit $ok
