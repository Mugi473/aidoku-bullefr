package main

// Réserve de pages traduites du PC : celles qu'il a faites (dossier « pages ») et celles reçues des appareils (« relais/pages »).
// Les appareils voient les deux. Rien ne part selon la date : seule la place maximum compte, et les pages lues il y a le plus longtemps partent d'abord.
import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	dePC     = "PC" // à la place de l'appareil, dans le nom d'une page faite ici
	bonRang  = 3    // qualité d'une page faite par un vrai traducteur : la même échelle que sur l'iPad
	verifie  = 100  // pages reçues entre deux vérifications de la place
	corrige  = "corrige"
	partiel  = "partiel" // page montrée, mais à refaire
	placePar = 50 << 30
)

// nomPage : contenu, réglages, qualité, appareil. Par exemple « 9f…-1k2j3-3-A1B2C3D4 ».
type nomPage struct {
	hash, sig, dev string
	rang           int
}

func lireNom(n string) (p nomPage, ok bool) {
	x := strings.Split(n, "-")
	if len(x) != 4 {
		return
	}
	r, e := strconv.Atoi(x[2])
	return nomPage{x[0], x[1], x[3], r}, e == nil
}

type infoPage struct {
	H string `json:"h"`
	S string `json:"s"`
	C string `json:"c"`
}
type reserve struct {
	mu                      sync.Mutex
	propres, relais, carnet string
	pret                    sync.Once
	noms                    map[string][]string // empreinte → pages venues des appareils, sans « .jpg »
	infos                   map[string]infoPage // empreinte → série et chapitre
	rangs                   map[string]int      // réglages → qualité
	limite                  int64
	recues                  int
	retraits                int64 // change à chaque page retirée : l'appareil redemande alors toute la liste
	attente                 sync.WaitGroup
}

func nouvelleReserve(propres, relais, carnet string) *reserve {
	return &reserve{propres: propres, relais: relais, carnet: carnet, limite: placePar, retraits: time.Now().UnixMilli()}
}

var laReserve = sync.OnceValue(func() *reserve {
	d := confDir()
	r := nouvelleReserve(filepath.Join(d, "pages"), filepath.Join(d, "relais", "pages"), filepath.Join(d, "pages.jsonl"))
	if n, e := strconv.ParseInt(os.Getenv("YOMIBULLE_PLACE"), 10, 64); e == nil {
		r.limite = n
	}
	return r
})

// charger lit une fois ce qui est déjà là
func (r *reserve) charger() {
	r.pret.Do(func() {
		noms, infos := map[string][]string{}, map[string]infoPage{}
		l, _ := os.ReadDir(r.relais)
		for _, x := range l {
			if n, ok := strings.CutSuffix(x.Name(), ".jpg"); ok {
				if p, ok := lireNom(n); ok {
					noms[p.hash] = append(noms[p.hash], n)
				}
			}
		}
		lignes := 0
		if f, e := os.Open(r.carnet); e == nil {
			s := bufio.NewScanner(f)
			s.Buffer(nil, 1<<20)
			for s.Scan() {
				var i infoPage
				if json.Unmarshal(s.Bytes(), &i) == nil && i.H != "" {
					infos[i.H] = i
				}
				lignes++
			}
			f.Close()
		}
		if lignes > 2*len(infos)+1000 {
			var b bytes.Buffer
			for _, i := range infos {
				x, _ := json.Marshal(i)
				b.Write(append(x, '\n'))
			}
			writeAtomic(filepath.Dir(r.carnet), filepath.Base(r.carnet), &b)
		}
		r.mu.Lock()
		r.noms, r.infos, r.rangs = noms, infos, map[string]int{}
		r.mu.Unlock()
	})
}

// noter retient de quel chapitre vient une page, pour pouvoir l'effacer plus tard
func (r *reserve) noter(hash, serie, chap string) {
	if serie == "" || len(serie) > 400 || len(chap) > 400 {
		return
	}
	r.charger()
	r.mu.Lock()
	defer r.mu.Unlock()
	i := infoPage{hash, serie, chap}
	if v := r.infos[hash]; v == i || chap == "" && v.S == serie {
		return
	}
	r.infos[hash] = i
	if f, e := os.OpenFile(r.carnet, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); e == nil {
		b, _ := json.Marshal(i)
		f.Write(append(b, '\n'))
		f.Close()
	}
}

var propre = regexp.MustCompile(`[^A-Za-z0-9]`)
var traducteurDe = regexp.MustCompile(`^\{"engine":"([^"]*)"`)

// rang d'une page faite ici : 0 pour le petit traducteur hors ligne. Ses bulles commencent par le nom du traducteur.
func (r *reserve) rang(f, sig string) int {
	r.mu.Lock()
	n, ok := r.rangs[sig]
	r.mu.Unlock()
	if ok {
		return n
	}
	x, e := os.Open(strings.TrimSuffix(f, ".jpg") + ".json")
	if e != nil {
		return bonRang
	}
	defer x.Close()
	b := make([]byte, 200)
	k, _ := x.Read(b)
	n = bonRang
	if m := traducteurDe.FindSubmatch(b[:k]); m != nil && len(m[1]) == 0 {
		n = 0
	}
	r.mu.Lock()
	r.rangs[sig] = n
	r.mu.Unlock()
	return n
}

// chemin du fichier : une page du PC est rangée sous un nom plus court
func (r *reserve) chemin(n string) string {
	e := filepath.Ext(n)
	if p, ok := lireNom(strings.TrimSuffix(n, e)); ok && p.dev == dePC {
		return filepath.Join(r.propres, p.hash+"-"+p.sig+e)
	}
	return filepath.Join(r.relais, n)
}

func (r *reserve) servir(q relReq) (*relRes, error) {
	if q.Op != "liste" && !relNom.MatchString(q.N) {
		return nil, errors.New("nom refusé")
	}
	r.charger()
	switch q.Op {
	case "liste":
		r.mu.Lock()
		out := &relRes{L: []relFichier{}, G: r.retraits}
		r.mu.Unlock()
		voir := func(d string, nom func(string) string) {
			l, _ := os.ReadDir(d)
			for _, x := range l {
				i, e := x.Info()
				if e != nil || !i.Mode().IsRegular() || q.J && !strings.HasSuffix(x.Name(), ".jpg") || i.ModTime().UnixMilli() < q.Dep {
					continue
				}
				if n := nom(x.Name()); relNom.MatchString(n) && strings.HasPrefix(n, q.N) {
					out.L = append(out.L, relFichier{n, i.ModTime().UnixMilli(), i.Size()})
				}
			}
		}
		voir(r.relais, func(n string) string { return n })
		voir(r.propres, func(n string) string {
			b, ok := strings.CutSuffix(n, ".jpg")
			h, sig, ok2 := strings.Cut(b, "-")
			if !ok || !ok2 || sig == partiel {
				return ""
			}
			return h + "-" + sig + "-" + strconv.Itoa(r.rang(filepath.Join(r.propres, n), sig)) + "-" + dePC + ".jpg"
		})
		return out, nil
	case "lire":
		b, e := os.ReadFile(r.chemin(q.N))
		if errors.Is(e, os.ErrNotExist) {
			return &relRes{}, nil
		}
		return &relRes{B: b}, e
	case "ecrire":
		n, image := strings.CutSuffix(q.N, ".jpg")
		p, ok := lireNom(n)
		if image && !ok || ok && p.dev == dePC {
			return nil, errors.New("nom refusé")
		}
		if e := writeAtomic(r.relais, q.N, bytes.NewReader(q.B)); e != nil {
			return nil, errors.New("Le PC n'a plus de place.")
		}
		if image {
			r.noter(p.hash, q.S, q.C)
			r.mu.Lock()
			if !slices.Contains(r.noms[p.hash], n) {
				r.noms[p.hash] = append(r.noms[p.hash], n)
			}
			r.recues++
			plein := r.recues%verifie == 0
			r.mu.Unlock()
			if plein {
				r.verifier()
			}
		}
		return &relRes{}, nil
	case "retirer":
		r.retirer(r.chemin(q.N))
		return &relRes{}, nil
	}
	return nil, errors.New("demande inconnue")
}

// retirer efface un fichier, et l'oublie
func (r *reserve) retirer(f string) bool {
	if os.Remove(f) != nil {
		return false
	}
	if n, ok := strings.CutSuffix(filepath.Base(f), ".jpg"); ok {
		r.mu.Lock()
		h, _, _ := strings.Cut(n, "-")
		if l := slices.DeleteFunc(slices.Clone(r.noms[h]), func(x string) bool { return x == n && filepath.Dir(f) == r.relais }); len(l) > 0 {
			r.noms[h] = l
		} else {
			delete(r.noms, h)
		}
		r.retraits = max(r.retraits+1, time.Now().UnixMilli())
		r.mu.Unlock()
	}
	return true
}

// cherche la page d'un appareil : corrigée à la main, puis faite avec les mêmes réglages, puis par un bon traducteur
func (r *reserve) cherche(hash string, sigs []string) string {
	r.charger()
	r.mu.Lock()
	l := slices.Clone(r.noms[hash])
	r.mu.Unlock()
	if len(l) == 0 {
		return ""
	}
	prendre := func(bon func(nomPage) bool) string {
		for _, n := range l {
			if p, ok := lireNom(n); ok && bon(p) {
				f := filepath.Join(r.relais, n+".jpg")
				if _, e := os.Stat(f); e == nil {
					return f
				}
			}
		}
		return ""
	}
	if f := prendre(func(p nomPage) bool { return p.sig == corrige }); f != "" {
		return f
	}
	for _, s := range sigs {
		if f := prendre(func(p nomPage) bool { return p.sig == propre.ReplaceAllString(s, "") }); f != "" {
			return f
		}
	}
	return prendre(func(p nomPage) bool { return p.rang >= bonRang })
}

// --- Place

type gardee struct {
	f, hash string
	n       int64
	t       time.Time
	main    bool // corrigée à la main
}

func (r *reserve) toutes() (l []gardee, total int64) {
	for _, d := range []string{r.propres, r.relais} {
		x, _ := os.ReadDir(d)
		textes, debut := map[string]int64{}, len(l)
		for _, f := range x {
			i, e := f.Info()
			if e != nil || f.IsDir() {
				continue
			}
			if n, ok := strings.CutSuffix(f.Name(), ".jpg"); ok {
				h, reste, _ := strings.Cut(n, "-")
				l = append(l, gardee{f: filepath.Join(d, f.Name()), hash: h, n: i.Size(), t: i.ModTime(), main: reste == corrige || strings.HasPrefix(reste, corrige+"-")})
			} else if n, ok := strings.CutSuffix(f.Name(), ".json"); ok {
				textes[filepath.Join(d, n+".jpg")] = i.Size()
			}
		}
		for i := debut; i < len(l); i++ {
			l[i].n += textes[l[i].f]
			total += l[i].n
		}
	}
	return
}
func (r *reserve) place() (octets int64, pages int) {
	l, t := r.toutes()
	return t, len(l)
}
func (r *reserve) supprimer(x gardee) bool {
	r.charger()
	ok := r.retirer(x.f)
	if ok {
		os.Remove(strings.TrimSuffix(x.f, ".jpg") + ".json")
	}
	return ok
}

// rogner efface les pages lues il y a le plus longtemps. Celles corrigées à la main restent.
func (r *reserve) rogner(limite int64) {
	l, t := r.toutes()
	slices.SortFunc(l, func(a, b gardee) int { return a.t.Compare(b.t) })
	for _, x := range l {
		if t <= limite {
			return
		}
		if !x.main && r.supprimer(x) {
			t -= x.n
		}
	}
}

// regler change la place maximum, 0 : sans limite
func (r *reserve) regler(limite int64) {
	r.mu.Lock()
	r.limite = limite
	r.mu.Unlock()
}
func (r *reserve) verifier() {
	r.mu.Lock()
	n := r.limite
	r.mu.Unlock()
	if n > 0 {
		r.attente.Go(func() { r.rogner(n) })
	}
}

// --- Ce qui est gardé, par série et par chapitre

type chapGarde struct {
	Chap   string `json:"chap"`
	Pages  int    `json:"pages"`
	Octets int64  `json:"octets"`
}
type serieGardee struct {
	Serie  string      `json:"serie"` // vide : envoyée par une ancienne version, sans le nom de sa série
	Pages  int         `json:"pages"`
	Octets int64       `json:"octets"`
	Chaps  []chapGarde `json:"chaps"`
}

func (r *reserve) series() []serieGardee {
	r.charger()
	l, _ := r.toutes()
	par, vues := map[string]map[string]*chapGarde{}, map[string]bool{}
	r.mu.Lock()
	for _, x := range l {
		i := r.infos[x.hash]
		if par[i.S] == nil {
			par[i.S] = map[string]*chapGarde{}
		}
		c := par[i.S][i.C]
		if c == nil {
			c = &chapGarde{Chap: i.C}
			par[i.S][i.C] = c
		}
		// la même page, faite par deux appareils, n'est qu'une page
		if c.Octets += x.n; !vues[x.hash] {
			c.Pages++
			vues[x.hash] = true
		}
	}
	r.mu.Unlock()
	out := []serieGardee{}
	for s, cs := range par {
		g := serieGardee{Serie: s}
		for _, c := range cs {
			g.Pages += c.Pages
			g.Octets += c.Octets
			g.Chaps = append(g.Chaps, *c)
		}
		slices.SortFunc(g.Chaps, func(a, b chapGarde) int { return strings.Compare(a.Chap, b.Chap) })
		out = append(out, g)
	}
	slices.SortFunc(out, func(a, b serieGardee) int {
		if (a.Serie == "") != (b.Serie == "") {
			return len(b.Serie) - len(a.Serie)
		}
		return strings.Compare(a.Serie, b.Serie)
	})
	return out
}

// effacer les pages d'une série, ou d'un seul de ses chapitres, corrections comprises
func (r *reserve) effacer(serie string, chap *string) {
	r.charger()
	l, _ := r.toutes()
	for _, x := range l {
		r.mu.Lock()
		i := r.infos[x.hash]
		r.mu.Unlock()
		if i.S == serie && (chap == nil || i.C == *chap) {
			r.supprimer(x)
		}
	}
}
