package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func reserveEssai(t *testing.T) *reserve {
	d := t.TempDir()
	return nouvelleReserve(filepath.Join(d, "pages"), filepath.Join(d, "relais"), filepath.Join(d, "pages.jsonl"))
}
func pose(t *testing.T, r *reserve, n, contenu, serie, chap string) {
	t.Helper()
	if _, e := r.servir(relReq{Op: "ecrire", D: "pages", N: n, B: []byte(contenu), S: serie, C: chap}); e != nil {
		t.Fatal(e)
	}
}
func propre1(t *testing.T, r *reserve, n, contenu string) {
	t.Helper()
	os.MkdirAll(r.propres, 0o755)
	if e := os.WriteFile(filepath.Join(r.propres, n), []byte(contenu), 0o600); e != nil {
		t.Fatal(e)
	}
}
func noms(t *testing.T, r *reserve, q relReq) string {
	t.Helper()
	q.Op, q.D = "liste", "pages"
	x, e := r.servir(q)
	if e != nil {
		t.Fatal(e)
	}
	l := []string{}
	for _, f := range x.L {
		l = append(l, f.N)
	}
	return strings.Join(l, " ")
}

func TestLesPagesDuPCSontProposeesAuxAppareils(t *testing.T) {
	r := reserveEssai(t)
	propre1(t, r, "aa-sig.jpg", "image")
	propre1(t, r, "aa-sig.json", `{"engine":"gemma","bubbles":[]}`)
	propre1(t, r, "bb-nul.jpg", "image")
	propre1(t, r, "bb-nul.json", `{"engine":"","bubbles":[]}`)
	propre1(t, r, "cc-partiel.jpg", "image")
	pose(t, r, "dd-x-3-AB.json", "{}", "", "")
	pose(t, r, "dd-x-3-AB.jpg", "image", "", "")
	if l := noms(t, r, relReq{J: true}); l != "dd-x-3-AB.jpg aa-sig-3-PC.jpg bb-nul-0-PC.jpg" {
		t.Error(l)
	}
	for n, attendu := range map[string]string{"aa-sig-3-PC.jpg": "image", "aa-sig-3-PC.json": `{"engine":"gemma","bubbles":[]}`, "dd-x-3-AB.json": "{}", "zz-x-3-PC.jpg": ""} {
		x, e := r.servir(relReq{Op: "lire", D: "pages", N: n})
		if e != nil || string(x.B) != attendu {
			t.Errorf("%s : %+v %v", n, x, e)
		}
	}
}
func TestUneListeCourteNeDitQueLeNouveau(t *testing.T) {
	r := reserveEssai(t)
	pose(t, r, "aa-x-3-AB.jpg", "1", "", "")
	vieux := time.Now().Add(-time.Hour)
	os.Chtimes(filepath.Join(r.relais, "aa-x-3-AB.jpg"), vieux, vieux)
	pose(t, r, "bb-x-3-AB.jpg", "1", "", "")
	if l := noms(t, r, relReq{J: true, Dep: time.Now().Add(-time.Minute).UnixMilli()}); l != "bb-x-3-AB.jpg" {
		t.Error(l)
	}
	a, _ := r.servir(relReq{Op: "liste", D: "pages"})
	r.servir(relReq{Op: "retirer", D: "pages", N: "aa-x-3-AB.jpg"})
	b, _ := r.servir(relReq{Op: "liste", D: "pages"})
	if a.G == b.G || b.G == 0 {
		t.Error("un retrait doit se voir, sinon l'appareil croit la page encore là")
	}
}
func TestUnePageAncienneReste(t *testing.T) {
	r := reserveEssai(t)
	pose(t, r, "aa-x-3-AB.jpg", "1", "", "")
	vieux := time.Now().Add(-400 * 24 * time.Hour)
	os.Chtimes(filepath.Join(r.relais, "aa-x-3-AB.jpg"), vieux, vieux)
	if l := noms(t, r, relReq{}); l != "aa-x-3-AB.jpg" {
		t.Errorf("effacée selon sa date : %q", l)
	}
}
func TestChercherUnePageDUnAutreAppareil(t *testing.T) {
	r := reserveEssai(t)
	for _, n := range []string{"aa-autre-3-AB.jpg", "aa-mien-3-CD.jpg", "bb-autre-3-AB.jpg", "cc-autre-1-AB.jpg", "dd-mien-3-AB.jpg", "dd-corrige-3-AB.jpg"} {
		pose(t, r, n, "1", "", "")
	}
	for h, attendu := range map[string]string{"aa": "aa-mien-3-CD.jpg", "bb": "bb-autre-3-AB.jpg", "cc": "", "dd": "dd-corrige-3-AB.jpg", "ee": ""} {
		f := r.cherche(h, []string{"mi-en"})
		if f != "" {
			f = filepath.Base(f)
		}
		if f != attendu {
			t.Errorf("%s : %q au lieu de %q", h, f, attendu)
		}
	}
	r.servir(relReq{Op: "retirer", D: "pages", N: "bb-autre-3-AB.jpg"})
	if f := r.cherche("bb", nil); f != "" {
		t.Errorf("retirée, et encore trouvée : %s", f)
	}
}
func TestLesPagesDejaLaSontConnuesAuLancement(t *testing.T) {
	a := reserveEssai(t)
	pose(t, a, "aa-x-3-AB.jpg", "1", "Solo", "ch. 1")
	b := nouvelleReserve(a.propres, a.relais, a.carnet)
	if b.cherche("aa", nil) == "" {
		t.Error("page oubliée au lancement")
	}
	if l := b.series(); len(l) != 1 || l[0].Serie != "Solo" || l[0].Chaps[0].Chap != "ch. 1" {
		t.Errorf("%+v", l)
	}
}
func TestEffacerUnChapitreUneSerieOuLeReste(t *testing.T) {
	r := reserveEssai(t)
	pose(t, r, "aa-x-3-AB.jpg", "12", "Solo", "1")
	pose(t, r, "aa-x-3-AB.json", "{}", "Solo", "1")
	pose(t, r, "bb-x-3-AB.jpg", "1", "Solo", "2")
	pose(t, r, "cc-x-3-AB.jpg", "1", "Titan", "1")
	pose(t, r, "dd-x-3-AB.jpg", "1", "", "")
	propre1(t, r, "aa-moi.jpg", "123")
	l := r.series()
	if len(l) != 3 || l[0].Serie != "Solo" || l[0].Chaps[0].Pages != 1 || l[0].Chaps[0].Octets != 7 || l[2].Serie != "" {
		t.Errorf("%+v", l)
	}
	un := "1"
	r.effacer("Solo", &un)
	if x := noms(t, r, relReq{J: true}); x != "bb-x-3-AB.jpg cc-x-3-AB.jpg dd-x-3-AB.jpg" {
		t.Error(x)
	}
	r.effacer("Solo", nil)
	r.effacer("", nil)
	if x := noms(t, r, relReq{}); x != "cc-x-3-AB.jpg" {
		t.Error(x)
	}
}
func TestLaPlaceCompteToutEtGardeLesCorrections(t *testing.T) {
	r := reserveEssai(t)
	pose(t, r, "aa-x-3-AB.jpg", "1234", "", "")
	pose(t, r, "aa-x-3-AB.json", "12", "", "")
	pose(t, r, "bb-corrige-3-AB.jpg", "1234", "", "")
	propre1(t, r, "cc-x.jpg", "1234")
	for i, f := range []string{filepath.Join(r.relais, "bb-corrige-3-AB.jpg"), filepath.Join(r.relais, "aa-x-3-AB.jpg"), filepath.Join(r.propres, "cc-x.jpg")} {
		d := time.Now().Add(time.Duration(i-9) * time.Hour)
		os.Chtimes(f, d, d)
	}
	if o, n := r.place(); o != 14 || n != 3 {
		t.Errorf("%d octets, %d pages", o, n)
	}
	r.rogner(8)
	if x := noms(t, r, relReq{}); x != "bb-corrige-3-AB.jpg cc-x-3-PC.jpg" {
		t.Error(x)
	}
}
func TestLaPlaceEstTenueQuandUnAppareilEnvoieTout(t *testing.T) {
	r := reserveEssai(t)
	r.regler(1000)
	for i := range 300 {
		pose(t, r, "p"+strings.Repeat("x", i%7)+string(rune('a'+i%26))+strings.Repeat("y", i/26)+"-x-3-AB.jpg", strings.Repeat("o", 100), "", "")
	}
	r.attente.Wait()
	if o, _ := r.place(); o > 1000+verifie*100 {
		t.Errorf("%d octets gardés", o)
	}
}
func TestUnNomPiegeEstRefuse(t *testing.T) {
	r := reserveEssai(t)
	for _, n := range []string{"../a.jpg", "a/b.jpg", "", `..\a-b-3-PC.jpg`} {
		if _, e := r.servir(relReq{Op: "lire", D: "pages", N: n}); e == nil {
			t.Errorf("%q accepté", n)
		}
	}
}

func TestUnePageSansChapitreGardeCeluiQuonConnait(t *testing.T) {
	r := reserveEssai(t)
	r.noter("aa", "Solo", "8")
	r.noter("aa", "Solo", "")
	if r.infos["aa"].C != "8" {
		t.Errorf("%+v", r.infos["aa"])
	}
}
