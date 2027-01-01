package main

import (
	"testing"
	"time"
)

func TestNuit(t *testing.T) {
	c := nuitConf{}.remplie()
	for h, want := range map[int]bool{22: false, 23: true, 3: true, 7: false, 12: false} {
		if c.dedans(time.Date(2027, 1, 1, h, 0, 0, 0, time.Local)) != want {
			t.Error(h)
		}
	}
	for s, want := range map[string]string{"Essai 001.cbz": "Essai 001", "Chapitre 012.cbz": "Chapitre 012.0", "Série - Ch.7.5.cbz": "Chapitre 007.5", "Tome 02.cbz": "Tome 002.0", "One Piece v01 c003.cbz": "Chapitre 003.0"} {
		if nomChap(s) != want {
			t.Error(s, nomChap(s))
		}
	}
	if cle("Se\u0301rie ") != "série" {
		t.Error("accents")
	}
}
