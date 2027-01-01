package main

import (
	"context"
	"testing"
	"time"
)

func sansTravail(t *testing.T) {
	t.Helper()
	dernierTravail.Store(0)
	travailRate.Store(false)
}

func TestLePCPeutDormirSansTraduction(t *testing.T) {
	sansTravail(t)
	if enTravail(time.Now()) {
		t.Error("rien à traduire : le PC peut dormir")
	}
}

func TestUneTraductionGardeLePCEveillePuisLeRelache(t *testing.T) {
	sansTravail(t)
	fauxOllama(t, func(int) (string, string) {
		if !enTravail(time.Now()) {
			t.Error("le PC doit rester éveillé pendant la demande")
		}
		return bonneReponse, "stop"
	})
	if _, e := translate(context.Background(), "", deuxBulles()); e != nil {
		t.Fatal(e)
	}
	if !enTravail(time.Now().Add(5 * time.Minute)) {
		t.Error("entre deux pages, le PC reste éveillé")
	}
	if enTravail(time.Now().Add(11 * time.Minute)) {
		t.Error("travail fini : le PC peut dormir")
	}
}

func TestDesEchecsRepetesNeGardentPasLePCEveille(t *testing.T) {
	sansTravail(t)
	fauxOllama(t, func(int) (string, string) { return "", "length" })
	translate(context.Background(), "", deuxBulles())
	dernierTravail.Store(time.Now().Add(-time.Hour).UnixMilli())
	translate(context.Background(), "", deuxBulles())
	if enTravail(time.Now()) {
		t.Error("Gemma ne répond plus : le PC ne doit pas rester éveillé pour rien")
	}
}
