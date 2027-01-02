//go:build !ios && !android

package main

// Atelier de l'application Windows : où vont les CBZ, et quels fichiers la page cachée a le droit de lire pour les convertir.
import (
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"sync"
)

// fichierChoisi : ce que la page sait d'un fichier. Son chemin complet reste ici.
type fichierChoisi struct {
	I      int    `json:"i"`
	Nom    string `json:"nom"`
	Rel    string `json:"rel"` // place dans le dossier choisi, vide pour un fichier seul
	Taille int64  `json:"taille"`
}

type choixFichiers struct {
	sync.Mutex
	l []string
}

var aConvertir choixFichiers

func (c *choixFichiers) ajouter(chemin string) int {
	c.Lock()
	defer c.Unlock()
	c.l = append(c.l, chemin)
	return len(c.l)
}
func (c *choixFichiers) chemin(i int) string {
	c.Lock()
	defer c.Unlock()
	if i < 1 || i > len(c.l) {
		return ""
	}
	return c.l[i-1]
}
func (c *choixFichiers) vider() {
	c.Lock()
	defer c.Unlock()
	c.l = nil
}

func init() { routesEnPlus = append(routesEnPlus, atelierRoutes) }

func atelierRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	mux.HandleFunc("PUT /api/cbz/dossier", auth(func(w http.ResponseWriter, r *http.Request) {
		var d string
		if json.NewDecoder(io.LimitReader(r.Body, 1<<16)).Decode(&d) != nil || !filepath.IsAbs(d) {
			http.Error(w, "dossier refusé", 400)
			return
		}
		dossierChoisi.Store(filepath.Clean(d))
		js(w, true)
	}))
	mux.HandleFunc("POST /api/convertir/fichiers", auth(func(w http.ResponseWriter, r *http.Request) {
		var q []struct{ C, Rel string }
		if json.NewDecoder(io.LimitReader(r.Body, 32<<20)).Decode(&q) != nil {
			http.Error(w, "liste illisible", 400)
			return
		}
		l := []fichierChoisi{}
		for _, x := range q {
			if s, e := os.Stat(x.C); e == nil && s.Mode().IsRegular() && filepath.IsAbs(x.C) {
				l = append(l, fichierChoisi{aConvertir.ajouter(x.C), filepath.Base(x.C), filepath.ToSlash(x.Rel), s.Size()})
			}
		}
		js(w, l)
	}))
	mux.HandleFunc("GET /api/convertir/fichier", auth(func(w http.ResponseWriter, r *http.Request) {
		i, _ := strconv.Atoi(r.URL.Query().Get("i"))
		f, e := os.Open(aConvertir.chemin(i))
		if e != nil {
			http.Error(w, "fichier introuvable", 404)
			return
		}
		defer f.Close()
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Cache-Control", "no-store")
		if s, e := f.Stat(); e == nil {
			w.Header().Set("Content-Length", strconv.FormatInt(s.Size(), 10))
		}
		io.Copy(w, f)
	}))
}
