//go:build !ios && !android

package main

// Liaison dans l'application Windows : le port partagé, la page cachée des chapitres reçus, et ce que l'application en montre.
import (
	"context"
	"net/http"
	"time"
)

// garderLiaison ouvre la liaison dès qu'un appareil est relié, et redemande le port tant qu'un autre Yomibulle le tient
func garderLiaison(ctx context.Context, pas time.Duration) {
	for {
		linkStart()
		select {
		case <-ctx.Done():
			return
		case <-time.After(pas):
		}
	}
}

// aFaire : des pages attendent, ou il ne reste que la relecture
func aFaire(j envoi) bool {
	if j.Fini {
		return false
	}
	for _, p := range j.Pages {
		if p.St == "recue" {
			return true
		}
	}
	return j.Total > 0 && len(j.Pages) == j.Total
}

// envoisEnCours : seulement si la liaison est à nous. Deux Yomibulle ouverts ne font pas deux fois le même chapitre.
func envoisEnCours() bool {
	links.Lock()
	ouvert := links.srv != nil
	links.Unlock()
	if !ouvert {
		return false
	}
	for _, j := range envois("") {
		if aFaire(j) {
			return true
		}
	}
	return false
}

// garderEnvois lance la page des chapitres reçus quand il y a du travail, et l'arrête après un moment sans rien
func garderEnvois(ctx context.Context, lancer func(context.Context) error, pas, repos time.Duration) {
	var fin context.CancelFunc
	var arrete chan struct{}
	dernier := time.Time{}
	for {
		if envoisEnCours() {
			dernier = time.Now()
			if fin == nil {
				var c context.Context
				c, fin = context.WithCancel(ctx)
				arrete = make(chan struct{})
				go func() { surveiller(c, lancer, attenteMoteur); close(arrete) }()
			}
		} else if fin != nil && time.Since(dernier) > repos {
			fin()
			<-arrete
			fin = nil
		}
		select {
		case <-ctx.Done():
			if fin != nil {
				fin()
				<-arrete
			}
			return
		case <-time.After(pas):
		}
	}
}

// finirEnvois attend la fin du chapitre en cours, sauf si plus rien n'avance
func finirEnvois(reste func() bool, avance func() time.Time, patience, pas time.Duration) {
	for reste() && time.Since(avance()) < patience {
		time.Sleep(pas)
	}
}

type vueAppareil struct {
	ID  string `json:"id"`
	Nom string `json:"nom"`
	Vu  int64  `json:"vu"` // dernière demande depuis l'ouverture, 0 : aucune
}
type vueEnvoi struct {
	ID     string `json:"id"`
	Dev    string `json:"dev"`
	Nom    string `json:"nom"`
	Serie  string `json:"serie"`
	Chap   string `json:"chap"`
	Faites int    `json:"faites"`
	Total  int    `json:"total"`
	Fini   bool   `json:"fini"`
	Etape  string `json:"etape"`
}
type vueLiaison struct {
	Ecoute    bool          `json:"ecoute"`
	Code      bool          `json:"code"` // un QR code attend d'être lu
	Appareils []vueAppareil `json:"appareils"`
	Envois    []vueEnvoi    `json:"envois"`
}

func liaison() vueLiaison {
	v := vueLiaison{Appareils: []vueAppareil{}, Envois: []vueEnvoi{}}
	links.Lock()
	linkLoad()
	v.Ecoute, v.Code = links.srv != nil, links.wait != nil && time.Now().Before(links.until)
	for _, d := range links.list {
		a := vueAppareil{ID: d.ID, Nom: d.Name}
		if t := links.vus[d.ID]; !t.IsZero() {
			a.Vu = t.UnixMilli()
		}
		v.Appareils = append(v.Appareils, a)
	}
	links.Unlock()
	for _, j := range envois("") {
		x := vueEnvoi{ID: j.ID, Dev: j.Dev, Nom: j.Nom, Serie: j.Serie, Chap: j.Chap, Total: j.Total, Fini: j.Fini, Etape: j.Etape}
		for _, p := range j.Pages {
			if p.St != "recue" {
				x.Faites++
			}
		}
		v.Envois = append(v.Envois, x)
	}
	return v
}

func liaisonRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	mux.HandleFunc("GET /api/liaison", auth(func(w http.ResponseWriter, r *http.Request) { js(w, liaison()) }))
}
