//go:build !ios && !android

package main

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestLeMoteurTombeEstRelance(t *testing.T) {
	ctx, fin := context.WithCancel(context.Background())
	n := 0
	surveiller(ctx, func(context.Context) error {
		if n++; n == 3 {
			fin()
		}
		return errors.New("tombé")
	}, func(int) time.Duration { return 0 })
	if n != 3 {
		t.Errorf("lancé %d fois au lieu de 3", n)
	}
}

func TestLeMoteurNEstPasRelanceApresLaFermeture(t *testing.T) {
	ctx, fin := context.WithCancel(context.Background())
	fin()
	surveiller(ctx, func(context.Context) error { t.Error("lancé après la fermeture"); return nil }, func(int) time.Duration { return 0 })
}

func TestLAttenteGranditPuisPlafonne(t *testing.T) {
	if a, b, c := attenteMoteur(1), attenteMoteur(3), attenteMoteur(50); a != time.Second || b != 4*time.Second || c != time.Minute {
		t.Errorf("attentes : %v %v %v", a, b, c)
	}
}

func TestLAdresseNArriveQueParLEntree(t *testing.T) {
	fini := make(chan struct{})
	u, e := lireAdresse(strings.NewReader("http://127.0.0.1:1/relais.html?t=a\n"), func() { close(fini) })
	if e != nil || u != "http://127.0.0.1:1/relais.html?t=a" {
		t.Errorf("adresse %q, erreur %v", u, e)
	}
	select {
	case <-fini: // le parent est parti
	case <-time.After(time.Second):
		t.Error("la fin du parent n'est pas vue")
	}
}

func TestLeMoteurRefuseUneAutreAdresse(t *testing.T) {
	if _, e := lireAdresse(strings.NewReader("https://exemple.fr/\n"), func() {}); e == nil {
		t.Error("seul le serveur local est accepté")
	}
}
