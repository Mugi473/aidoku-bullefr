# Choisit un modèle et la version d'iOS la plus récente qui l'accepte (certaines sont réservées à un seul modèle)
import json, re, subprocess, sys
def get(kind): return json.loads(subprocess.check_output(["xcrun", "simctl", "list", kind, "-j"]))[kind]
runtimes = sorted((r for r in get("runtimes") if r["isAvailable"] and r.get("platform") == "iOS"),
                  key=lambda r: [int(v) for v in r["version"].split(".")], reverse=True)
types = get("devicetypes")
for pattern in sys.argv[1:]:
    for t in reversed([t for t in types if re.search(pattern, t["name"])]):
        for r in runtimes:
            if t["identifier"] in [d["identifier"] for d in r.get("supportedDeviceTypes", [])]:
                print(t["identifier"], r["identifier"]); sys.exit()
