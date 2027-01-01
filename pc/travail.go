package main

// Le PC ne reste éveillé que pendant une traduction : chaque étape réussie compte pour quelques minutes.
import (
	"context"
	"net/http"
	"sync/atomic"
	"time"
)

const resteEveille = 10 * time.Minute // plus long qu'une page, et le temps que l'appareil reprenne les siennes

var dernierTravail atomic.Int64 // en millisecondes
var travailRate atomic.Bool     // la dernière demande a échoué : les essais suivants ne comptent plus

func travaille() { dernierTravail.Store(time.Now().UnixMilli()) }

func enTravail(t time.Time) bool { return t.Sub(time.UnixMilli(dernierTravail.Load())) < resteEveille }

// demande entoure une traduction ou une relecture
func demande(ctx context.Context) func(ok bool) {
	if !travailRate.Load() {
		travaille()
	}
	return func(ok bool) {
		if ok {
			travaille()
		}
		if ok || ctx.Err() == nil { // interrompue par une page plus pressée : ce n'est pas un échec
			travailRate.Store(!ok)
		}
	}
}

// la fenêtre prévient pendant ses propres traductions
func travailRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	mux.HandleFunc("POST /api/travail", auth(func(w http.ResponseWriter, r *http.Request) { travaille(); js(w, true) }))
}
