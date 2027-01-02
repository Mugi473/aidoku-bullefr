//go:build !ios && !android

package main

// Traduction pendant la lecture, pour l'application Windows. L'application dit quel chapitre est ouvert et quelle page est à l'écran ;
// la page cachée demande ici quoi lire, quoi traduire ensemble, et pose les pages finies. Tout le choix de l'ordre est dans ce fichier.
import (
	"bytes"
	"cmp"
	"compress/flate"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

type refPage struct {
	C string `json:"c"`
	I int    `json:"i"` // à partir de 1
}

// lectPage : où se trouve l'image dans le CBZ
type lectPage struct {
	Debut     int64 `json:"debut"`
	Taille    int64 `json:"taille"`
	Compresse bool  `json:"compresse"`
}
type lectChap struct {
	ID    string     `json:"id"`
	Cbz   string     `json:"cbz"`
	Serie string     `json:"serie"`
	Chap  string     `json:"chap"`
	Mode  string     `json:"mode"`
	Pages []lectPage `json:"pages,omitempty"`
}

// lecture : ce que l'application veut en ce moment. Sans chapitre, le lecteur est fermé ou la traduction éteinte.
type lecture struct {
	Chaps   []lectChap `json:"chaps"`
	C       string     `json:"c"`
	De      int        `json:"de"`
	A       int        `json:"a"`
	Avance  int        `json:"avance"`
	Tout    bool       `json:"tout"`
	Suivant bool       `json:"suivant"`
	Vite    bool       `json:"vite"`   // Gemma en une passe
	Limite  int64      `json:"limite"` // place pour les pages gardées, en octets
}
type lectEtat struct {
	St      string `json:"st"` // rien, cours, ok, vide, err
	F       string `json:"f,omitempty"`
	V       int    `json:"v,omitempty"`
	Msg     string `json:"msg,omitempty"`
	hash    string
	refaire bool
	absente bool // cherchée parmi les pages gardées, en vain
	lue     bool // son texte est demandé ou reçu
}
type lectErreur struct {
	Kind string `json:"kind"`
	Msg  string `json:"msg"`
}
type lectVue struct {
	V      int                         `json:"v"`
	Moteur bool                        `json:"moteur"`
	Pages  map[string]map[int]lectEtat `json:"pages"`
	Erreur *lectErreur                 `json:"erreur,omitempty"`
}

// demandeLire : la prochaine image à lire. I vaut 0 quand il faut d'abord la signature du chapitre.
type demandeLire struct {
	refPage
	Chap    lectChap `json:"chap"`
	Total   int      `json:"total"`
	Refaire bool     `json:"refaire"`
	Vite    bool     `json:"vite"`
}

// lueMoteur : une page lue, qui attend son texte
type lueMoteur struct {
	C      string `json:"c"`
	I      int    `json:"i"`
	N      int    `json:"n"`
	Pages  int    `json:"pages"`
	Bulles int    `json:"bulles"`
	Sig    string `json:"sig"`
}
type evenement struct {
	Type string          `json:"type"` // interrompre, appel
	ID   int             `json:"id,omitempty"`
	F    string          `json:"f,omitempty"`
	O    json.RawMessage `json:"o,omitempty"`
}

const (
	maxLues      = 12  // au-delà, lire plus vite ne sert à rien et occupe la mémoire
	avecAffichee = 2   // pages lues en plus de celle affichée, tant qu'elle n'est pas finie
	loin         = 100 // à partir d'ici, personne n'attend la page
	feuillette   = time.Second
)

type liseuse struct {
	mu      sync.Mutex
	dir     string
	res     *reserve
	l       lecture
	v       int
	change  chan struct{}
	pages   map[refPage]*lectEtat
	sigs    map[string][]string
	erreur  *lectErreur
	jusqua  time.Time
	encours []refPage
	evs     []evenement
	appels  map[int]chan []byte
	n       int
	gardees int
	vivant  bool
	dernier time.Time // dernier changement de page
	calme   time.Time // on feuillette : rien de neuf n'est lu avant
}

func nouvelleLiseuse(dir string) *liseuse {
	os.MkdirAll(dir, 0o755)
	return &liseuse{dir: dir, res: nouvelleReserve(dir, filepath.Join(dir, "relais"), filepath.Join(dir, "pages.jsonl")), v: 1, change: make(chan struct{}), pages: map[refPage]*lectEtat{}, sigs: map[string][]string{}, appels: map[int]chan []byte{}}
}

// bouge réveille tous ceux qui attendent. Verrou tenu.
func (l *liseuse) bouge() {
	l.v++
	close(l.change)
	l.change = make(chan struct{})
}

// attendre rappelle f à chaque changement, jusqu'à ce qu'elle rende vrai
func (l *liseuse) attendre(r *http.Request, f func() bool) {
	fin := time.After(25 * time.Second)
	for {
		l.mu.Lock()
		c := l.change
		l.mu.Unlock()
		if f() {
			return
		}
		select {
		case <-c:
		case <-time.After(time.Second): // une panne qui s'achève ne réveille personne
		case <-fin:
			return
		case <-r.Context().Done():
			return
		}
	}
}

func (l *liseuse) chap(id string) *lectChap {
	for i := range l.l.Chaps {
		if l.l.Chaps[i].ID == id {
			return &l.l.Chaps[i]
		}
	}
	return nil
}

// rangs : l'urgence de chaque page voulue, 0 pour celles à l'écran
func (l *liseuse) rangs() map[refPage]int {
	r, k := map[refPage]int{}, slices.IndexFunc(l.l.Chaps, func(c lectChap) bool { return c.ID == l.l.C })
	if k < 0 {
		return r
	}
	c, d, w := l.l.Chaps[k], 0, l.l
	for i := max(1, w.De); i <= min(w.A, len(c.Pages)); i++ {
		r[refPage{c.ID, i}] = 0
	}
	for i := w.A + 1; i <= len(c.Pages); i++ {
		if d++; d <= w.Avance {
			r[refPage{c.ID, i}] = d
		} else if w.Tout {
			r[refPage{c.ID, i}] = loin + d
		}
	}
	avant := 1
	if c.Mode == "w" {
		avant = 2
	}
	for i := w.De - 1; i >= 1; i-- {
		if n := w.De - i; n <= avant {
			r[refPage{c.ID, i}] = w.Avance + n
		} else if w.Tout {
			r[refPage{c.ID, i}] = 10000 + n
		}
	}
	if k+1 < len(w.Chaps) {
		s := w.Chaps[k+1]
		for i := range s.Pages {
			if d++; d <= w.Avance {
				r[refPage{s.ID, i + 1}] = d
			} else if w.Suivant {
				r[refPage{s.ID, i + 1}] = 20000 + i
			}
		}
	}
	return r
}

func (l *liseuse) page(r refPage) *lectEtat {
	p := l.pages[r]
	if p == nil {
		p = &lectEtat{}
		l.pages[r] = p
	}
	return p
}

func (l *liseuse) vouloir(w lecture) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.l.Vite != w.Vite { // les pages gardées ne sont pas les mêmes
		l.sigs = map[string][]string{}
		for _, p := range l.pages {
			if p.St != "cours" {
				p.St, p.absente = "", false
			}
		}
	}
	// Pages tournées coup sur coup : lire celles qui ne font que passer retarderait celle où l'on s'arrête
	if n := time.Now(); l.l.C == w.C && l.l.De != w.De {
		if d := n.Sub(l.dernier); d < feuillette {
			l.calme = n.Add(max(d*13/10, feuillette/4))
			time.AfterFunc(time.Until(l.calme), func() { l.mu.Lock(); l.bouge(); l.mu.Unlock() })
		}
		l.dernier = n
	}
	l.l = w
	for r := range l.pages {
		if l.chap(r.C) == nil {
			delete(l.pages, r)
		}
	}
	for c := range l.sigs {
		if l.chap(c) == nil {
			delete(l.sigs, c)
		}
	}
	l.ceder()
	if l.attendue() {
		cederEnvois()
	}
	l.bouge()
}

// attendue : une page à l'écran n'est pas prête. Verrou tenu.
func (l *liseuse) attendue() bool {
	for x, k := range l.rangs() {
		if s := l.page(x).St; k == 0 && (s == "" || s == "cours") {
			return l.erreur == nil
		}
	}
	return false
}

// occupee : la page affichée ou l'une des suivantes attend. Le reste du chapitre se partage le temps avec les chapitres reçus.
func (l *liseuse) occupee() bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.erreur != nil {
		return false
	}
	for x, k := range l.rangs() {
		if s := l.page(x).St; k < loin && (s == "" || s == "cours") {
			return true
		}
	}
	return false
}

// ceder abandonne la traduction en cours si une page affichée, qui n'en fait pas partie, attend la sienne, ou si le lecteur est fermé
func (l *liseuse) ceder() {
	if len(l.encours) == 0 {
		return
	}
	r := l.rangs()
	for _, x := range l.encours {
		if p, ok := r[x]; ok && p == 0 {
			return
		}
	}
	presse := len(r) == 0
	for x, p := range r {
		if p == 0 {
			st := l.page(x).St
			presse = presse || st == "" || st == "cours"
		}
	}
	if presse {
		l.encours = nil
		l.evs = append(l.evs, evenement{Type: "interrompre"})
	}
}

func (l *liseuse) signer(c string, s []string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.chap(c) != nil {
		l.sigs[c] = s
		l.bouge()
	}
}

// regler : traducteur ou style changé, tout est à revoir
func (l *liseuse) regler() {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.sigs, l.pages, l.erreur = map[string][]string{}, map[refPage]*lectEtat{}, nil
	if len(l.encours) > 0 {
		l.encours = nil
		l.evs = append(l.evs, evenement{Type: "interrompre"})
	}
	l.bouge()
}

// bonjour : un moteur neuf ne sait rien de ce que l'ancien avait commencé
func (l *liseuse) bonjour() {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, p := range l.pages {
		if p.St == "cours" {
			p.St = ""
		}
	}
	l.sigs, l.encours, l.vivant = map[string][]string{}, nil, true
	l.evs = slices.DeleteFunc(l.evs, func(e evenement) bool { return e.Type == "interrompre" })
	l.bouge()
}

func (l *liseuse) fichier(hash, sig string) string {
	return filepath.Join(l.dir, hash+"-"+propre.ReplaceAllString(sig, "")+".jpg")
}

// trouver cherche une page déjà faite, ici ou sur un appareil : celle corrigée à la main d'abord
func (l *liseuse) trouver(hash string, sigs []string) (string, bool) {
	autre := l.res.cherche(hash, sigs)
	voir := func(f string) bool { _, e := os.Stat(f); return e == nil }
	f := l.fichier(hash, corrige)
	if !voir(f) {
		f = ""
		if p, _ := lireNom(strings.TrimSuffix(filepath.Base(autre), ".jpg")); p.sig != corrige {
			for _, s := range sigs {
				if x := l.fichier(hash, s); voir(x) {
					f = x
					break
				}
			}
		}
		if f == "" {
			f = autre
		}
	}
	if f == "" {
		return "", false
	}
	st, e := os.Stat(f)
	n := time.Now()
	os.Chtimes(f, n, n) // la date dit ce qui a été lu récemment
	return f, e == nil && st.Size() == 0
}

// image lit une page dans son CBZ
func (c *lectChap) image(i int) ([]byte, error) {
	if i < 1 || i > len(c.Pages) {
		return nil, errors.New("page inconnue")
	}
	p := c.Pages[i-1]
	f, e := os.Open(c.Cbz)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	t := make([]byte, 30)
	if _, e = f.ReadAt(t, p.Debut); e != nil {
		return nil, e
	}
	if p.Taille < 0 || p.Taille > maxEnvoi {
		return nil, errors.New("page trop grande")
	}
	b := make([]byte, p.Taille)
	if _, e = f.ReadAt(b, p.Debut+30+int64(t[26])+int64(t[27])<<8+int64(t[28])+int64(t[29])<<8); e != nil {
		return nil, e
	}
	if p.Compresse {
		return io.ReadAll(io.LimitReader(flate.NewReader(bytes.NewReader(b)), maxEnvoi))
	}
	return b, nil
}

// empreinte d'une image : la même que sur l'iPad
func empreinte(b []byte) string { h := sha256.Sum256(b); return hex.EncodeToString(h[:16]) }

// prochaine rend l'image à lire, ou rien. Les pages déjà gardées sont reprises au passage. lues : pages qui attendent déjà leur texte.
func (l *liseuse) prochaine(lues int) *demandeLire {
	for {
		l.mu.Lock()
		r, passe := l.rangs(), time.Now().Before(l.calme)
		ordre := make([]refPage, 0, len(r))
		for x := range r {
			if p := l.page(x); p.St == "" && !(passe && (r[x] > 0 || p.absente)) {
				ordre = append(ordre, x)
			}
		}
		if len(ordre) == 0 {
			l.mu.Unlock()
			return nil
		}
		x := slices.MinFunc(ordre, func(a, b refPage) int { return cmp.Or(cmp.Compare(r[a], r[b]), cmp.Compare(a.I, b.I)) })
		c := *l.chap(x.C)
		// la page affichée attend son texte : lire loin devant prendrait au traducteur le GPU qu'ils partagent
		attend := false
		for y, k := range r {
			if s := l.page(y).St; k == 0 && (s == "" || s == "cours") {
				attend = true
			}
		}
		if lues >= maxLues && r[x] >= loin || attend && r[x] > 0 && lues > avecAffichee {
			l.mu.Unlock()
			return nil
		}
		d := &demandeLire{refPage: x, Chap: c, Total: len(c.Pages), Vite: l.l.Vite}
		d.Chap.Pages = nil
		sigs, connu := l.sigs[x.C]
		if !connu {
			l.mu.Unlock()
			d.I = 0
			return d
		}
		p := l.page(x)
		p.St, p.lue, d.Refaire = "cours", false, p.refaire
		l.mu.Unlock()
		// le disque est lu sans retenir les autres
		b, e := c.image(x.I)
		h := empreinte(b)
		var f string
		var vide bool
		if e == nil && !d.Refaire {
			f, vide = l.trouver(h, sigs)
		}
		l.mu.Lock()
		p.hash, p.absente = h, f == ""
		switch {
		case e == nil && f == "" && passe:
			if p.St == "cours" {
				p.St = ""
			}
			l.mu.Unlock()
			continue
		case e != nil:
			p.St, p.Msg = "err", "Cette page est illisible."
		case f != "":
			p.V++
			if p.St, p.F = "ok", f; vide {
				p.St, p.F = "vide", ""
			}
		default:
			l.mu.Unlock()
			return d
		}
		l.bouge()
		l.mu.Unlock()
	}
}

// choisir prend, parmi les pages lues, celles à traduire ensemble. perdues : celles que plus personne ne veut.
func (l *liseuse) choisir(lues []lueMoteur) (groupe, perdues []refPage) {
	l.mu.Lock()
	defer l.mu.Unlock()
	r, q := l.rangs(), []lueMoteur{}
	for _, x := range lues {
		if _, ok := r[refPage{x.C, x.I}]; ok && l.page(refPage{x.C, x.I}).St == "cours" {
			q = append(q, x)
		} else {
			perdues = append(perdues, refPage{x.C, x.I})
			if p := l.pages[refPage{x.C, x.I}]; p != nil && p.St == "cours" {
				p.St = ""
			}
		}
	}
	l.encours = nil
	if len(q) == 0 || l.erreur != nil && time.Now().Before(l.jusqua) {
		return
	}
	rang := func(x lueMoteur) int { return r[refPage{x.C, x.I}] }
	slices.SortFunc(q, func(a, b lueMoteur) int { return cmp.Or(cmp.Compare(rang(a), rang(b)), cmp.Compare(a.I, b.I)) })
	// une page affichée n'est pas encore lue : elle passe avant les autres, qui occuperaient le traducteur de longues secondes
	if rang(q[0]) > 0 {
		for x, k := range r {
			if s := l.page(x); k == 0 && (s.St == "" || s.St == "cours" && !s.lue) {
				return
			}
		}
	}
	p, n := q[0], 0
	pages, bulles := p.Pages, p.Bulles
	// la page affichée ne doit pas attendre le texte de toutes les suivantes
	if rang(p) == 0 {
		if bulles /= 2; l.chap(p.C).Mode != "w" {
			pages = 1
		}
	}
	for _, x := range q {
		if x.C != p.C || x.Sig != p.Sig {
			continue
		}
		if len(groupe) > 0 && (len(groupe) >= pages || n+x.N > bulles) {
			break
		}
		n += x.N
		groupe = append(groupe, refPage{x.C, x.I})
	}
	for _, x := range groupe {
		l.page(x).lue = true
	}
	l.encours = groupe
	return
}

// pressee rend la place, dans la liste, de la page à dessiner d'abord
func (l *liseuse) pressee(q []refPage) (k int) {
	l.mu.Lock()
	defer l.mu.Unlock()
	r, mieux := l.rangs(), math.MaxInt
	for i, x := range q {
		if n, ok := r[x]; ok && n < mieux {
			k, mieux = i, n
		}
	}
	return
}

// finir garde une page et la montre
func (l *liseuse) finir(x refPage, sig, st string, image []byte, bulles, msg string) error {
	l.mu.Lock()
	p := l.pages[x]
	if p == nil || p.hash == "" { // chapitre quitté
		l.mu.Unlock()
		return nil
	}
	h := p.hash
	if c := l.chap(x.C); c != nil {
		defer l.res.noter(h, c.Serie, c.Chap)
	}
	l.mu.Unlock()
	f := l.fichier(h, sig)
	if st == "ok" || st == "vide" {
		if bulles != "" {
			if e := writeAtomic(l.dir, strings.TrimSuffix(filepath.Base(f), ".jpg")+".json", strings.NewReader(bulles)); e != nil {
				return e
			}
		}
		if e := writeAtomic(l.dir, filepath.Base(f), bytes.NewReader(image)); e != nil {
			return e
		}
		travaille()
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.encours = slices.DeleteFunc(l.encours, func(y refPage) bool { return y == x })
	if l.pages[x] != p {
		return nil
	}
	if sig != partiel && st != "err" && !slices.Contains(l.sigs[x.C], sig) { // réglages changés entre-temps
		p.St = ""
		l.bouge()
		return nil
	}
	p.St, p.Msg, p.refaire, p.V = st, msg, false, p.V+1
	if st == "ok" {
		p.F = f
	} else if st == "vide" {
		p.F = ""
	}
	if st != "err" {
		l.erreur = nil
	}
	if l.gardees++; l.gardees%200 == 0 && l.l.Limite > 0 {
		go l.res.rogner(l.l.Limite)
	}
	l.bouge()
	return nil
}

// panne : le traducteur ne répond pas. Ce qui peut revenir tout seul est redemandé, le reste attend l'utilisateur.
func (l *liseuse) panne(kind, msg string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.erreur, l.encours = &lectErreur{kind, msg}, nil
	l.jusqua = time.Now().Add(365 * 24 * time.Hour)
	if kind == "local" || kind == "reseau" || kind == "limite" {
		l.jusqua = time.Now().Add(15 * time.Second)
	}
	l.bouge()
}
func (l *liseuse) reessayer() {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.erreur = nil
	for _, p := range l.pages {
		if p.St == "err" {
			p.St, p.Msg = "", ""
		}
	}
	l.bouge()
}
func (l *liseuse) refaire(x refPage) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if p := l.page(x); p.St != "cours" {
		p.St, p.refaire = "", true
		l.bouge()
	}
}

// relire : la page commencée n'a pas abouti, elle repart de zéro
func (l *liseuse) relire(x refPage) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if p := l.pages[x]; p != nil && p.St == "cours" {
		p.St = ""
		l.bouge()
	}
}

func (l *liseuse) etat() lectVue {
	l.mu.Lock()
	defer l.mu.Unlock()
	v := lectVue{V: l.v, Moteur: l.vivant, Pages: map[string]map[int]lectEtat{}, Erreur: l.erreur}
	for r, p := range l.pages {
		if p.St == "" && p.F == "" {
			continue
		}
		if v.Pages[r.C] == nil {
			v.Pages[r.C] = map[int]lectEtat{}
		}
		v.Pages[r.C][r.I] = *p
	}
	return v
}

// --- Demandes faites au moteur par l'application : réglages, liste des traducteurs

func (l *liseuse) evenement() *evenement {
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(l.evs) == 0 {
		return nil
	}
	e := l.evs[0]
	l.evs = l.evs[1:]
	return &e
}
func (l *liseuse) appeler(f string, o json.RawMessage, d time.Duration) ([]byte, error) {
	l.mu.Lock()
	l.n++
	id, c := l.n, make(chan []byte, 1)
	l.appels[id] = c
	l.evs = append(l.evs, evenement{Type: "appel", ID: id, F: f, O: o})
	l.bouge()
	l.mu.Unlock()
	defer func() {
		l.mu.Lock()
		delete(l.appels, id)
		l.evs = slices.DeleteFunc(l.evs, func(e evenement) bool { return e.ID == id })
		l.mu.Unlock()
	}()
	select {
	case b := <-c:
		return b, nil
	case <-time.After(d):
		return nil, errors.New("Le moteur ne répond pas.")
	}
}
func (l *liseuse) repondre(id int, b []byte) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if c := l.appels[id]; c != nil {
		c <- b
		delete(l.appels, id)
	}
}

// --- Routes

var lise = sync.OnceValue(func() *liseuse {
	l := nouvelleLiseuse(filepath.Join(confDir(), "pages"))
	l.res = laReserve()
	return l
})

func init() {
	routesEnPlus = append(routesEnPlus, lectureRoutes, liaisonRoutes)
	lectureOccupee = func() bool { return lise().occupee() }
}

func lectureRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	lit := func(r *http.Request, v any) error {
		return json.NewDecoder(io.LimitReader(r.Body, 2*maxEnvoi)).Decode(v)
	}
	route := func(nom string, f func(r *http.Request) (any, error)) {
		mux.HandleFunc(nom, auth(func(w http.ResponseWriter, r *http.Request) {
			v, e := f(r)
			if e != nil {
				w.Header().Set("Content-Type", "application/json")
				w.WriteHeader(502)
				json.NewEncoder(w).Encode(lectErreur{"autre", e.Error()})
				return
			}
			js(w, v)
		}))
	}
	ref := func(r *http.Request) refPage {
		i, _ := strconv.Atoi(r.URL.Query().Get("i"))
		return refPage{r.URL.Query().Get("c"), i}
	}
	// côté application
	route("PUT /api/lecture", func(r *http.Request) (any, error) {
		var w lecture
		if e := lit(r, &w); e != nil {
			return nil, e
		}
		lise().vouloir(w)
		if len(w.Chaps) > 0 {
			reveilleMoteur()
			go localChauffe()
		}
		return true, nil
	})
	route("GET /api/lecture/etat", func(r *http.Request) (any, error) {
		n, _ := strconv.Atoi(r.URL.Query().Get("v"))
		var v lectVue
		lise().attendre(r, func() bool { v = lise().etat(); return v.V != n })
		return v, nil
	})
	route("POST /api/lecture/refaire", func(r *http.Request) (any, error) { lise().refaire(ref(r)); return true, nil })
	route("POST /api/lecture/reessayer", func(r *http.Request) (any, error) { lise().reessayer(); return true, nil })
	route("POST /api/lecture/regler", func(r *http.Request) (any, error) { lise().regler(); return true, nil })
	route("POST /api/lecture/chauffe", func(r *http.Request) (any, error) { reveilleMoteur(); go localChauffe(); return true, nil })
	route("POST /api/lecture/appel", func(r *http.Request) (any, error) {
		var q struct {
			F string
			O json.RawMessage
		}
		if e := lit(r, &q); e != nil {
			return nil, e
		}
		reveilleMoteur()
		b, e := lise().appeler(q.F, q.O, 40*time.Second)
		return json.RawMessage(b), e
	})
	route("GET /api/lecture/place", func(r *http.Request) (any, error) {
		o, n := laReserve().place()
		return map[string]any{"octets": o, "pages": n}, nil
	})
	route("POST /api/lecture/rogner", func(r *http.Request) (any, error) {
		n, e := strconv.ParseInt(r.URL.Query().Get("n"), 10, 64)
		if e != nil || n < 0 {
			return nil, errors.New("limite illisible")
		}
		laReserve().rogner(n)
		if n == 0 {
			lise().regler()
		}
		return true, nil
	})
	route("PUT /api/lecture/place", func(r *http.Request) (any, error) { // 0 : sans limite
		n, e := strconv.ParseInt(r.URL.Query().Get("n"), 10, 64)
		if e != nil || n < 0 {
			return nil, errors.New("limite illisible")
		}
		laReserve().regler(n)
		if n > 0 {
			laReserve().rogner(n)
		}
		return true, nil
	})
	route("GET /api/reserve", func(r *http.Request) (any, error) { return laReserve().series(), nil })
	route("POST /api/reserve/effacer", func(r *http.Request) (any, error) {
		var q struct {
			Serie string
			Chap  *string
		}
		if e := lit(r, &q); e != nil {
			return nil, e
		}
		laReserve().effacer(q.Serie, q.Chap)
		lise().regler()
		return true, nil
	})
	// côté moteur
	route("POST /api/lecture/bonjour", func(r *http.Request) (any, error) { lise().bonjour(); return true, nil })
	route("GET /api/lecture/prochaine", func(r *http.Request) (any, error) {
		n, e := strconv.Atoi(r.URL.Query().Get("lues"))
		if e != nil {
			n = math.MaxInt
		}
		return lise().prochaine(n), nil
	})
	route("POST /api/lecture/pressee", func(r *http.Request) (any, error) {
		var q []refPage
		if e := lit(r, &q); e != nil {
			return nil, e
		}
		return lise().pressee(q), nil
	})
	route("POST /api/lecture/relire", func(r *http.Request) (any, error) { lise().relire(ref(r)); return true, nil })
	route("GET /api/lecture/attendre", func(r *http.Request) (any, error) {
		n, _ := strconv.Atoi(r.URL.Query().Get("v"))
		v := n
		lise().attendre(r, func() bool { lise().mu.Lock(); defer lise().mu.Unlock(); v = lise().v; return v != n })
		return v, nil
	})
	route("PUT /api/lecture/signatures", func(r *http.Request) (any, error) {
		var s []string
		if e := lit(r, &s); e != nil {
			return nil, e
		}
		lise().signer(ref(r).C, s)
		return true, nil
	})
	mux.HandleFunc("GET /api/lecture/image", auth(func(w http.ResponseWriter, r *http.Request) {
		x := ref(r)
		lise().mu.Lock()
		c := lise().chap(x.C)
		lise().mu.Unlock()
		if c == nil {
			http.NotFound(w, r)
			return
		}
		b, e := c.image(x.I)
		if e != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", http.DetectContentType(b))
		w.Write(b)
	}))
	route("GET /api/lecture/bulles", func(r *http.Request) (any, error) {
		lise().mu.Lock()
		p := lise().pages[ref(r)]
		f := ""
		if p != nil && p.St == "ok" {
			f = p.F
		}
		lise().mu.Unlock()
		if f == "" {
			return "", nil
		}
		b, _ := os.ReadFile(strings.TrimSuffix(f, ".jpg") + ".json")
		return string(b), nil
	})
	route("POST /api/lecture/choisir", func(r *http.Request) (any, error) {
		var q []lueMoteur
		if e := lit(r, &q); e != nil {
			return nil, e
		}
		g, p := lise().choisir(q)
		return map[string]any{"groupe": g, "perdues": p}, nil
	})
	route("PUT /api/lecture/page", func(r *http.Request) (any, error) {
		var q struct {
			St, Sig, Msg, Bulles string
			B64                  []byte
			Tranches             [][]byte
			W, H                 int
		}
		e := lit(r, &q)
		if e == nil && len(q.Tranches) > 0 {
			q.B64, e = recoller(q.Tranches, q.W, q.H)
		}
		if e == nil && !slices.Contains([]string{"ok", "vide", "err"}, q.St) {
			e = errors.New("état inconnu")
		}
		if e == nil {
			e = lise().finir(ref(r), q.Sig, q.St, q.B64, q.Bulles, q.Msg)
		}
		return true, e
	})
	route("PUT /api/lecture/panne", func(r *http.Request) (any, error) {
		var q lectErreur
		if e := lit(r, &q); e != nil {
			return nil, e
		}
		lise().panne(q.Kind, q.Msg)
		return true, nil
	})
	route("GET /api/lecture/evenement", func(r *http.Request) (any, error) {
		var v *evenement
		lise().attendre(r, func() bool { v = lise().evenement(); return v != nil })
		return v, nil
	})
	route("PUT /api/lecture/reponse", func(r *http.Request) (any, error) {
		b, e := io.ReadAll(io.LimitReader(r.Body, 8<<20))
		lise().repondre(ref(r).I, b)
		return true, e
	})
}
