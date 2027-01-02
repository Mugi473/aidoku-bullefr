//go:build !ios && !android

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// cbzEssai : n pages sans compression, l'une derrière l'autre, avec leur en-tête de 30 octets
func cbzEssai(t *testing.T, nom string, n int) lectChap {
	t.Helper()
	f := filepath.Join(t.TempDir(), nom+".cbz")
	c, tout := lectChap{ID: nom, Cbz: f, Serie: "S", Chap: nom, Mode: "m"}, []byte{}
	for i := 1; i <= n; i++ {
		d := []byte(fmt.Sprintf("image %s %d", nom, i))
		c.Pages = append(c.Pages, lectPage{Debut: int64(len(tout)), Taille: int64(len(d))})
		tout = append(append(tout, make([]byte, 30)...), d...)
	}
	if e := os.WriteFile(f, tout, 0o600); e != nil {
		t.Fatal(e)
	}
	return c
}
func lectEssai(t *testing.T, c ...lectChap) *liseuse {
	l := nouvelleLiseuse(t.TempDir())
	l.vouloir(lecture{Chaps: c, C: c[0].ID, De: 1, A: 1, Avance: 3, Tout: true, Suivant: true})
	for _, x := range c {
		l.signer(x.ID, []string{"sig"})
	}
	l.dernier = time.Time{}
	return l
}
func suite(l *liseuse, n int) (r []string) {
	for range n {
		d := l.prochaine(0)
		if d == nil {
			break
		}
		r = append(r, fmt.Sprintf("%s%d", d.C, d.I))
	}
	return
}
func egal(t *testing.T, a, b any) {
	t.Helper()
	if fmt.Sprint(a) != fmt.Sprint(b) {
		t.Errorf("%v au lieu de %v", a, b)
	}
}

func TestLaPageAfficheePuisLaSuitePuisLeChapitreSuivant(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 7), cbzEssai(t, "b", 2), cbzEssai(t, "c", 2))
	w := l.l
	w.De, w.A = 3, 4
	l.vouloir(w)
	egal(t, suite(l, 20), "[a3 a4 a5 a6 a7 a2 a1 b1 b2]")
}
func TestEnFinDeChapitreLeSuivantEstLaSuite(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 9), cbzEssai(t, "b", 9))
	w := l.l
	w.De, w.A = 8, 8
	l.vouloir(w)
	egal(t, suite(l, 5), "[a8 a9 b1 b2 a7]")
}
func TestSansToutLeChapitreSeulesLesPagesProches(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 20), cbzEssai(t, "b", 2))
	w := l.l
	w.Tout, w.Suivant = false, false
	l.vouloir(w)
	egal(t, suite(l, 20), "[a1 a2 a3 a4]")
}
func TestUnePageGardeeNEstPasRefaite(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 2))
	l.prochaine(0)
	if e := l.finir(refPage{"a", 1}, "sig", "ok", []byte("jpg"), "{}", ""); e != nil {
		t.Fatal(e)
	}
	f := l.etat().Pages["a"][1].F
	if b, _ := os.ReadFile(f); string(b) != "jpg" {
		t.Errorf("fichier %q : %q", f, b)
	}
	// relecture plus tard : reprise du disque ; avec d'autres réglages : refaite
	m := nouvelleLiseuse(l.dir)
	m.vouloir(l.l)
	m.signer("a", []string{"autre", "sig"})
	egal(t, suite(m, 9), "[a2]")
	egal(t, m.etat().Pages["a"][1].St, "ok")
	m.regler()
	m.signer("a", []string{"neuve"})
	egal(t, suite(m, 9), "[a1 a2]")
}
func TestUnePageSansTexteEstRetenue(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 1))
	l.prochaine(0)
	l.finir(refPage{"a", 1}, "sig", "vide", nil, "", "")
	m := nouvelleLiseuse(l.dir)
	m.vouloir(l.l)
	m.signer("a", []string{"sig"})
	egal(t, suite(m, 9), "[]")
	egal(t, m.etat().Pages["a"][1].St, "vide")
}
func TestUnePagePasSureSeraRefaite(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 1))
	l.prochaine(0)
	l.finir(refPage{"a", 1}, "partiel", "ok", []byte("jpg"), "{}", "")
	egal(t, l.etat().Pages["a"][1].St, "ok")
	m := nouvelleLiseuse(l.dir)
	m.vouloir(l.l)
	m.signer("a", []string{"sig"})
	egal(t, suite(m, 9), "[a1]")
}
func TestTropDePagesLuesSeulesLesUrgentesPassent(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 40))
	l.prochaine(0)
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	var r []string
	for {
		d := l.prochaine(12)
		if d == nil {
			break
		}
		r = append(r, fmt.Sprint(d.I))
	}
	egal(t, r, "[2 3 4]")
}
func lues(c string, n int, l ...int) (r []lueMoteur) {
	for _, i := range l {
		r = append(r, lueMoteur{C: c, I: i, N: n, Pages: 6, Bulles: 18, Sig: "sig"})
	}
	return
}
func TestLaPageAfficheePartSeuleLesAutresEnsemble(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 30))
	suite(l, 9)
	g, _ := l.choisir(lues("a", 5, 4, 3, 2, 1))
	egal(t, g, "[{a 1}]")
	g, _ = l.choisir(lues("a", 5, 4, 3, 2, 6))
	egal(t, g, "[{a 2} {a 3} {a 4}]")
}
func TestEnWebtoonLaPageAfficheePrendSesVoisines(t *testing.T) {
	c := cbzEssai(t, "a", 30)
	c.Mode = "w"
	l := lectEssai(t, c)
	suite(l, 9)
	g, _ := l.choisir(lues("a", 4, 1, 2, 3))
	egal(t, g, "[{a 1} {a 2}]")
}
func TestLaPageAfficheeEncoreEnLecturePasseAvant(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 30))
	suite(l, 2)
	g, _ := l.choisir(lues("a", 4, 2)) // la 1 est encore lue : la 2 ne doit pas occuper Gemma
	egal(t, len(g), 0)
	g, _ = l.choisir(lues("a", 4, 1, 2))
	egal(t, g, "[{a 1}]")
	g, _ = l.choisir(lues("a", 4, 2)) // la 1 a son texte, elle se dessine : la suite n'attend pas
	egal(t, g, "[{a 2}]")
}
func TestUnePageAfficheeRelueRepasseAvant(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 30))
	suite(l, 2)
	l.choisir(lues("a", 4, 1, 2))
	l.relire(refPage{"a", 1})
	suite(l, 1)
	g, _ := l.choisir(lues("a", 4, 2))
	egal(t, len(g), 0)
}
func TestTantQueLaPageAfficheeAttendPeuDePagesSontLuesEnAvance(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 30))
	n := 0
	for l.prochaine(n) != nil {
		n++
	}
	egal(t, n, 3) // la 1 et deux d'avance : le reste du GPU est pour le traducteur
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	if l.prochaine(3) == nil {
		t.Error("la page est faite, l'avance doit reprendre")
	}
}
func TestUnGroupeDepasseEstAbandonne(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 30))
	suite(l, 9)
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	l.choisir(lues("a", 4, 2, 3, 4))
	w := l.l
	w.De, w.A = 4, 4
	l.vouloir(w)
	if l.evenement() != nil {
		t.Error("la page affichée est dans le groupe : il doit finir")
	}
	w.De, w.A = 5, 5
	l.vouloir(w)
	if e := l.evenement(); e == nil {
		t.Error("le groupe est derrière, la page affichée attend pour rien")
	}
}

// aller montre une page, après un temps d'arrêt sur la précédente
func aller(l *liseuse, p int, arret time.Duration) {
	l.dernier = time.Now().Add(-arret)
	w := l.l
	w.De, w.A = p, p
	l.vouloir(w)
}
func TestLesPagesDepasseesAttendentLaPageAffichee(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 60))
	suite(l, 9)
	aller(l, 30, time.Minute)
	// la page 30 n'est pas encore lue, ni même commencée
	g, _ := l.choisir(lues("a", 4, 2, 3, 4))
	egal(t, len(g), 0)
}
func TestLaPageAfficheeInterromptMemeLesSuivantes(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 60))
	suite(l, 9)
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	l.choisir(lues("a", 4, 4, 5))
	aller(l, 3, time.Minute)
	if l.evenement() == nil {
		t.Error("la page affichée attend la fin des suivantes")
	}
}
func TestEnFeuilletantRienNEstLu(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 60))
	aller(l, 10, 300*time.Millisecond)
	if d := l.prochaine(0); d != nil {
		t.Errorf("page %d lue pour rien", d.I)
	}
	l.calme = time.Now()
	egal(t, suite(l, 1), "[a10]")
	// une page tournée normalement n'attend pas
	aller(l, 20, 2*time.Second)
	egal(t, suite(l, 1), "[a20]")
}
func TestEnFeuilletantLesPagesGardeesSontMontrees(t *testing.T) {
	c := cbzEssai(t, "a", 60)
	l := lectEssai(t, c)
	aller(l, 10, time.Minute)
	suite(l, 1)
	l.finir(refPage{"a", 10}, "sig", "ok", []byte("x"), "{}", "")
	m := nouvelleLiseuse(l.dir)
	m.vouloir(lecture{Chaps: []lectChap{c}, C: "a", De: 1, A: 1, Avance: 3, Tout: true})
	m.signer("a", []string{"sig"})
	aller(m, 10, 300*time.Millisecond)
	if m.prochaine(0) != nil {
		t.Error("une page est lue en feuilletant")
	}
	egal(t, m.etat().Pages["a"][10].St, "ok")
}
func TestOnDessineDAbordLaPageAffichee(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 60))
	aller(l, 30, time.Minute)
	egal(t, l.pressee([]refPage{{"a", 4}, {"a", 31}, {"a", 30}, {"autre", 1}}), 2)
	egal(t, l.pressee([]refPage{{"autre", 1}, {"a", 4}}), 1)
}
func TestUnePageQuOnNeVeutPlusEstOubliee(t *testing.T) {
	a, b := cbzEssai(t, "a", 3), cbzEssai(t, "b", 3)
	l := lectEssai(t, a)
	suite(l, 9)
	l.vouloir(lecture{Chaps: []lectChap{b}, C: "b", De: 1, A: 1, Avance: 3, Tout: true})
	g, perdues := l.choisir(lues("a", 1, 1, 2))
	egal(t, len(g), 0)
	egal(t, perdues, "[{a 1} {a 2}]")
}
func TestSauterLoinInterromptUneTraductionLointaine(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 60))
	suite(l, 20)
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	l.choisir(lues("a", 5, 10, 11, 12))
	w := l.l
	w.De, w.A = 1, 1
	l.vouloir(w)
	if e := l.evenement(); e != nil {
		t.Errorf("interrompu pour rien : %v", e)
	}
	w.De, w.A = 40, 40
	l.vouloir(w)
	if e := l.evenement(); e == nil || e.Type != "interrompre" {
		t.Errorf("pas interrompu : %v", e)
	}
	egal(t, suite(l, 1), "[a40]")
}
func TestLeTraducteurAbsentEstRedemandePlusTard(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 3))
	suite(l, 3)
	l.panne("local", "Ollama est fermé.")
	g, _ := l.choisir(lues("a", 1, 1))
	egal(t, len(g), 0)
	egal(t, l.etat().Erreur.Msg, "Ollama est fermé.")
	l.jusqua = time.Now().Add(-time.Second)
	g, _ = l.choisir(lues("a", 1, 1))
	egal(t, len(g), 1)
	l.finir(refPage{"a", 1}, "sig", "ok", []byte("x"), "{}", "")
	if l.etat().Erreur != nil {
		t.Error("l'erreur reste affichée")
	}
	l.panne("cle", "Il manque une clé.")
	if time.Until(l.jusqua) < time.Hour {
		t.Error("une clé manquante ne revient pas toute seule")
	}
	l.reessayer()
	g, _ = l.choisir(lues("a", 1, 2))
	egal(t, len(g), 1)
}
func TestLeMoteurRelanceReprendSesPages(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 2))
	suite(l, 2)
	l.bonjour()
	l.signer("a", []string{"sig"})
	egal(t, suite(l, 9), "[a1 a2]")
}
func TestRefaireUnePage(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 3))
	suite(l, 3)
	for i := 1; i <= 3; i++ {
		l.finir(refPage{"a", i}, "sig", "ok", []byte("x"), "{}", "")
	}
	l.refaire(refPage{"a", 2})
	egal(t, l.etat().Pages["a"][2].F != "", true) // l'ancienne reste montrée en attendant
	d := l.prochaine(0)
	egal(t, d.I, 2)
	egal(t, d.Refaire, true)
	egal(t, suite(l, 9), "[]")
}
func TestLesPlusVieillesPagesPartentDAbord(t *testing.T) {
	l := nouvelleLiseuse(t.TempDir())
	for i, n := range []string{"a-s", "b-corrige", "c-s", "d-s"} {
		f := filepath.Join(l.dir, n+".jpg")
		os.WriteFile(f, make([]byte, 1000), 0o600)
		os.WriteFile(filepath.Join(l.dir, n+".json"), make([]byte, 100), 0o600)
		q := time.Now().Add(time.Duration(i-10) * time.Hour)
		os.Chtimes(f, q, q)
	}
	l.res.rogner(3400)
	r, _ := filepath.Glob(filepath.Join(l.dir, "*.jpg"))
	for i := range r {
		r[i] = filepath.Base(r[i])
	}
	egal(t, r, "[b-corrige.jpg c-s.jpg d-s.jpg]")
	o, n := l.res.place()
	egal(t, fmt.Sprint(o, n), "3300 3")
}
func TestAppelerLeMoteur(t *testing.T) {
	l := nouvelleLiseuse(t.TempDir())
	go func() {
		for {
			if e := l.evenement(); e != nil {
				l.repondre(e.ID, []byte(`{"choisi":"x"}`))
				return
			}
			time.Sleep(time.Millisecond)
		}
	}()
	b, e := l.appeler("etat", nil, 2*time.Second)
	egal(t, string(b), `{"choisi":"x"}`)
	egal(t, e, nil)
	_, e = l.appeler("etat", nil, 10*time.Millisecond)
	if e == nil {
		t.Error("un moteur muet doit donner une erreur")
	}
}
