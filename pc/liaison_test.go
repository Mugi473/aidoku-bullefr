//go:build !ios && !android

package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func donneesEssai(t *testing.T) {
	t.Helper()
	avant := dataDir
	dataDir = t.TempDir()
	t.Cleanup(func() { dataDir = avant })
}

func TestUnChapitreRecuReveilleSaPage(t *testing.T) {
	p := func(st ...string) map[int]pageEnvoi {
		m := map[int]pageEnvoi{}
		for i, s := range st {
			m[i+1] = pageEnvoi{St: s}
		}
		return m
	}
	for nom, x := range map[string]struct {
		j   envoi
		oui bool
	}{
		"rien reçu":          {envoi{Total: 2, Pages: p()}, false},
		"une page attend":    {envoi{Total: 2, Pages: p("recue")}, true},
		"la suite tarde":     {envoi{Total: 2, Pages: p("ok")}, false},
		"reste la relecture": {envoi{Total: 2, Pages: p("ok", "err")}, true},
		"fini":               {envoi{Total: 2, Pages: p("ok", "ok"), Fini: true}, false},
	} {
		if aFaire(x.j) != x.oui {
			t.Error(nom)
		}
	}
}

func TestLaFermetureAttendLeChapitreMaisPasPourToujours(t *testing.T) {
	n := 0
	finirEnvois(func() bool { n++; return n < 4 }, func() time.Time { return time.Now() }, time.Minute, time.Millisecond)
	if n != 4 {
		t.Errorf("regardé %d fois", n)
	}
	fini := make(chan bool)
	go func() {
		finirEnvois(func() bool { return true }, func() time.Time { return time.Now().Add(-time.Hour) }, time.Minute, time.Millisecond)
		close(fini)
	}()
	select {
	case <-fini:
	case <-time.After(2 * time.Second):
		t.Error("Gemma ne répond plus : il faut renoncer")
	}
}

func TestLaLecturePasseAvantLesChapitresRecus(t *testing.T) {
	l := lectEssai(t, cbzEssai(t, "a", 3))
	if !l.occupee() {
		t.Error("la page affichée attend : les chapitres reçus aussi")
	}
	l.panne("local", "éteint")
	if l.occupee() {
		t.Error("traducteur en panne : rien ne sert d'attendre")
	}
	l.reessayer()
	for i := 1; i <= 3; i++ {
		l.prochaine(0)
		l.finir(refPage{"a", i}, "sig", "ok", []byte("x"), "", "")
	}
	if l.occupee() {
		t.Error("tout est prêt : place aux chapitres reçus")
	}
}

func TestUneTraductionRecueCedeEtLeDit(t *testing.T) {
	parti := make(chan struct{})
	h := enSecond(func(w http.ResponseWriter, r *http.Request) {
		close(parti)
		<-r.Context().Done()
		w.WriteHeader(502)
		json.NewEncoder(w).Encode(map[string]string{"kind": "local", "msg": "arrêtée"})
	})
	w, r := httptest.NewRecorder(), httptest.NewRequest("POST", "/api/translate", nil)
	r.Header.Set("X-Envois", "1")
	go func() { <-parti; cederEnvois() }()
	h(w, r)
	if !strings.Contains(w.Body.String(), `"interrompu"`) {
		t.Error(w.Body.String())
	}
	// celle du lecteur ne s'arrête pas
	w, r = httptest.NewRecorder(), httptest.NewRequest("POST", "/api/translate", nil)
	enSecond(func(w http.ResponseWriter, r *http.Request) {
		cederEnvois()
		if r.Context().Err() != nil {
			t.Error("la lecture a été coupée")
		}
	})(w, r)
}

func TestLAppareilEchangeSesPagesEtSonNomApparait(t *testing.T) {
	donneesEssai(t)
	laReserve = func() func() *reserve { r := reserveEssai(t); return func() *reserve { return r } }()
	links.Lock()
	avant := links.list
	d := device{ID: "0123456789abcdef", Name: "iPad", Key: []byte(strings.Repeat("k", 32))}
	links.list, links.loaded, links.seen = []device{d}, true, map[string]time.Time{}
	links.Unlock()
	defer func() { links.Lock(); links.list = avant; links.Unlock() }()
	s := httptest.NewServer(http.HandlerFunc(linkServe))
	defer s.Close()
	hote, port, _ := strings.Cut(strings.TrimPrefix(s.URL, "http://"), ":")
	p := &pcLink{ID: d.ID, Key: d.Key, Hosts: []string{hote}}
	json.Unmarshal([]byte(port), &p.Port)
	dire := func(q relReq) *relRes {
		q.D = "pages"
		x, e := p.ask(context.Background(), hote, linkReq{Op: "relais", R: &q})
		if e != nil || x.Msg != "" {
			t.Fatal(e, x)
		}
		return x.R
	}
	dire(relReq{Op: "ecrire", N: "aa-x-3-AB.jpg", B: []byte("image"), S: "Solo", C: "1"})
	if x := dire(relReq{Op: "liste", J: true}); len(x.L) != 1 || x.G == 0 {
		t.Errorf("%+v", x)
	}
	if x := dire(relReq{Op: "lire", N: "aa-x-3-AB.jpg"}); string(x.B) != "image" {
		t.Errorf("%q", x.B)
	}
	v := liaison()
	if len(v.Appareils) != 1 || v.Appareils[0].Nom != "iPad" || time.Since(time.UnixMilli(v.Appareils[0].Vu)) > time.Minute {
		t.Errorf("%+v", v)
	}
}

func TestLePortOccupeEstRedemande(t *testing.T) {
	t.Setenv("BULLEFR_TEST_PORT", "0")
	links.Lock()
	avant := links.list
	links.list, links.loaded = []device{{ID: "0123456789abcdef"}}, true
	links.Unlock()
	ctx, fin := context.WithCancel(context.Background())
	defer func() {
		fin()
		links.Lock()
		if links.srv != nil {
			links.srv.Close()
			links.srv = nil
		}
		links.list = avant
		links.Unlock()
	}()
	go garderLiaison(ctx, 5*time.Millisecond)
	for range 200 {
		if liaison().Ecoute {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Error("la liaison ne s'ouvre pas")
}
