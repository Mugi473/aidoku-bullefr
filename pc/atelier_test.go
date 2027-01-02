//go:build !ios && !android

package main

import (
	"archive/zip"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func atelierEssai(t *testing.T) (*httptest.Server, func(m, chemin, corps string) (int, string)) {
	t.Helper()
	donneesEssai(t)
	t.Setenv("BULLEFR_TEST_PORT", "0")
	dossierChoisi.Store("")
	s := httptest.NewUnstartedServer(nil)
	s.Config.Handler = handler("jeton", s.Listener.Addr().String())
	s.Start()
	t.Cleanup(func() { s.Close(); phoneStop(); dossierChoisi.Store(""); aConvertir.vider() })
	return s, func(m, chemin, corps string) (int, string) {
		r, _ := http.NewRequest(m, s.URL+"/api/"+chemin, strings.NewReader(corps))
		r.Header.Set("X-Token", "jeton")
		x, e := http.DefaultClient.Do(r)
		if e != nil {
			t.Fatal(e)
		}
		defer x.Body.Close()
		b, _ := io.ReadAll(x.Body)
		return x.StatusCode, string(b)
	}
}
func enJSON(v any) string { b, _ := json.Marshal(v); return string(b) }

func TestLesCBZConvertisVontDansLaBibliotheque(t *testing.T) {
	_, demande := atelierEssai(t)
	d := t.TempDir()
	if c, b := demande("PUT", "cbz/dossier", enJSON(d)); c != 200 {
		t.Fatal(c, b)
	}
	demande("POST", "cbz?serie=Essai&name=Tome+01", "")
	demande("PUT", "cbz?page=001.jpg", "image")
	demande("DELETE", "cbz?ok=1", "")
	z, e := zip.OpenReader(filepath.Join(d, "Essai", "Tome 01.cbz"))
	if e != nil {
		t.Fatal(e)
	}
	defer z.Close()
	if len(z.File) != 1 || z.File[0].Name != "001.jpg" {
		t.Error(z.File)
	}
	if c, b := demande("GET", "cbz?serie=Essai&name=Tome+01.cbz", ""); c != 200 || strings.TrimSpace(b) != "true" {
		t.Error("il existe maintenant", c, b)
	}
}

func TestLeDossierDesCBZDoitEtreEntier(t *testing.T) {
	_, demande := atelierEssai(t)
	if c, _ := demande("PUT", "cbz/dossier", enJSON("ailleurs")); c == 200 {
		t.Error("un chemin relatif dépend de l'endroit où le programme est lancé")
	}
}

func TestSeulsLesFichiersChoisisSontLus(t *testing.T) {
	_, demande := atelierEssai(t)
	f := filepath.Join(t.TempDir(), "Série T01.pdf")
	os.WriteFile(f, []byte("contenu"), 0o644)
	if c, _ := demande("GET", "convertir/fichier?i=1", ""); c != 404 {
		t.Error("rien n'a été choisi", c)
	}
	c, b := demande("POST", "convertir/fichiers", enJSON([]map[string]string{{"c": f}, {"c": f + ".absent"}}))
	var l []fichierChoisi
	json.Unmarshal([]byte(b), &l)
	if c != 200 || len(l) != 1 || l[0].Nom != "Série T01.pdf" || l[0].Taille != 7 {
		t.Fatal(c, b)
	}
	if strings.Contains(b, "ailleurs") || strings.Contains(b, filepath.Base(filepath.Dir(f))) {
		t.Error("la page n'a pas besoin du chemin", b)
	}
	if c, b := demande("GET", "convertir/fichier?i="+strconv.Itoa(l[0].I), ""); c != 200 || b != "contenu" {
		t.Error(c, b)
	}
}

func TestLEnvoiMontreLaBibliotheque(t *testing.T) {
	_, demande := atelierEssai(t)
	d := t.TempDir()
	os.MkdirAll(filepath.Join(d, "Ma série"), 0o755)
	os.WriteFile(filepath.Join(d, "Ma série", "Chapitre 001.cbz"), []byte("zip"), 0o644)
	demande("PUT", "cbz/dossier", enJSON(d))
	c, b := demande("POST", "phone", "")
	var l []string
	json.Unmarshal([]byte(b), &l)
	if c != 200 || len(l) == 0 || !strings.HasPrefix(l[0], "http://127.0.0.1:") {
		t.Fatal("pendant un essai, seulement ce PC", c, b)
	}
	lire := func(u string) string {
		r, e := http.Get(u)
		if e != nil {
			return e.Error()
		}
		defer r.Body.Close()
		x, _ := io.ReadAll(r.Body)
		return string(x)
	}
	if p := lire(l[0]); !strings.Contains(p, "Ma série") || strings.Contains(p, "Tachimanga") {
		t.Error(p)
	}
	if p := lire(l[0] + "cbz?s=Ma+s%C3%A9rie&f=Chapitre+001.cbz"); p != "zip" {
		t.Error(p)
	}
	demande("DELETE", "phone", "")
	if p := lire(l[0]); strings.Contains(p, "Ma série") {
		t.Error("fermé : plus rien ne doit répondre")
	}
}
