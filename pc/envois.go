package main

// Chapitres envoyés par l'iPad ou l'iPhone. Le PC les garde sur le disque, les traduit seul, et l'appareil vient chercher les pages quand il veut.
import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/draw"
	"image/jpeg"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type pageEnvoi struct {
	St  string `json:"st"` // recue, ok, vide, err
	V   int    `json:"v"`  // augmente à chaque changement : l'appareil sait quoi reprendre
	Msg string `json:"msg,omitempty"`
}
type envoi struct {
	ID       string            `json:"id"`
	Serie    string            `json:"serie"`
	Chap     string            `json:"chap"`
	Mode     string            `json:"mode"`
	Model    string            `json:"model"`
	Total    int               `json:"total"`
	Vite     bool              `json:"vite"`
	Memoire  bool              `json:"memoire"`
	Relire   bool              `json:"relire"`
	Resumer  bool              `json:"resumer"`
	Contexte json.RawMessage   `json:"contexte,omitempty"` // lexique, personnages, histoire et style, venus de l'appareil
	Pages    map[int]pageEnvoi `json:"pages"`
	Etape    string            `json:"etape,omitempty"`
	Fini     bool              `json:"fini"`
	Erreur   string            `json:"erreur,omitempty"`
	Histoire json.RawMessage   `json:"histoire,omitempty"`
	Date     int64             `json:"date"`
	Dev      string            `json:"dev,omitempty"`
	Nom      string            `json:"nom,omitempty"`     // nom de l'appareil
}
type envReq struct {
	Op  string `json:"op"` // ouvrir, page, etat, prendre, retirer
	Job *envoi `json:"job,omitempty"`
	ID  string `json:"id,omitempty"`
	I   int    `json:"i,omitempty"`
	B   []byte `json:"b,omitempty"`
}
type envRes struct {
	Jobs   []envoi `json:"jobs,omitempty"`
	B      []byte  `json:"b,omitempty"`
	Bulles string  `json:"bulles,omitempty"`
	V      int     `json:"v,omitempty"`
}

const maxEnvoi = 96 << 20 // une image de webtoon peut être immense

var envMu sync.Mutex
var envoisDev = regexp.MustCompile(`^[0-9a-f]{16}$`)

func envoisDir() string              { return filepath.Join(confDir(), "envois") }
func envoiDir(dev, id string) string { return filepath.Join(envoisDir(), dev, id) }
func envoiOK(dev, id string) bool    { return envoisDev.MatchString(dev) && projID.MatchString(id) }
func envoiLire(dev, id string) (*envoi, error) {
	if !envoiOK(dev, id) {
		return nil, errors.New("envoi inconnu")
	}
	b, e := os.ReadFile(filepath.Join(envoiDir(dev, id), "envoi.json"))
	if e != nil {
		return nil, e
	}
	var j envoi
	if e = json.Unmarshal(b, &j); e != nil {
		return nil, e
	}
	if j.Pages == nil {
		j.Pages = map[int]pageEnvoi{}
	}
	j.Dev = dev
	return &j, nil
}
func envoiEcrire(j *envoi) error {
	b, _ := json.Marshal(j)
	return writeAtomic(envoiDir(j.Dev, j.ID), "envoi.json", bytes.NewReader(b))
}

// envoiChanger relit, modifie et enregistre, sans que deux demandes se marchent dessus
func envoiChanger(dev, id string, f func(*envoi) error) error {
	envMu.Lock()
	defer envMu.Unlock()
	j, e := envoiLire(dev, id)
	if e != nil {
		return e
	}
	if e = f(j); e != nil {
		return e
	}
	return envoiEcrire(j)
}
func envois(dev string) []envoi {
	l := []envoi{}
	ds, _ := os.ReadDir(envoisDir())
	for _, d := range ds {
		if dev != "" && d.Name() != dev {
			continue
		}
		js, _ := os.ReadDir(filepath.Join(envoisDir(), d.Name()))
		for _, x := range js {
			j, e := envoiLire(d.Name(), x.Name())
			if e != nil {
				continue
			}
			if time.Since(time.UnixMilli(j.Date)) > 14*24*time.Hour { // jamais repris : la place est rendue
				os.RemoveAll(envoiDir(d.Name(), x.Name()))
				continue
			}
			l = append(l, *j)
		}
	}
	slices.SortStableFunc(l, func(a, b envoi) int { return int(a.Date - b.Date) })
	return l
}
func envoiNom(i int, t string) string { return fmt.Sprintf("%s%04d", t, i) }

// envoisServir répond à un appareil relié
func envoisServir(d *device, q envReq) (*envRes, error) {
	dev := d.ID
	switch q.Op {
	case "ouvrir":
		j := q.Job
		if j != nil {
			j.Model = strings.TrimPrefix(j.Model, "pc:")
		}
		if j == nil || !envoiOK(dev, j.ID) || j.Total < 1 || j.Total > 2000 || models()[j.Model].Provider != "local" {
			return nil, errors.New("Le PC ne peut pas préparer ce chapitre.")
		}
		envMu.Lock()
		defer envMu.Unlock()
		if old, e := envoiLire(dev, j.ID); e == nil { // l'app reprend un envoi interrompu
			old.Contexte = nil
			return &envRes{Jobs: []envoi{*old}}, nil
		}
		j.Dev, j.Nom, j.Date, j.Pages, j.Fini, j.Erreur, j.Etape, j.Histoire = dev, d.Name, time.Now().UnixMilli(), map[int]pageEnvoi{}, false, "", "", nil
		if e := envoiEcrire(j); e != nil {
			return nil, errors.New("Le PC n'a plus de place.")
		}
		return &envRes{Jobs: []envoi{{ID: j.ID, Pages: j.Pages}}}, nil
	case "page":
		if !envoiOK(dev, q.ID) || q.I < 1 || len(q.B) == 0 {
			return nil, errors.New("page illisible")
		}
		if _, e := envoiLire(dev, q.ID); e != nil {
			return nil, errors.New("Ce chapitre n'est plus sur le PC.")
		}
		if e := writeAtomic(envoiDir(dev, q.ID), envoiNom(q.I, "p"), bytes.NewReader(q.B)); e != nil {
			return nil, errors.New("Le PC n'a plus de place.")
		}
		return &envRes{}, envoiChanger(dev, q.ID, func(j *envoi) error {
			if q.I > j.Total {
				return errors.New("page inconnue")
			}
			j.Pages[q.I] = pageEnvoi{St: "recue", V: j.Pages[q.I].V}
			travaille()
			j.Fini = false
			return nil
		})
	case "etat":
		l := envois(dev)
		for i := range l {
			l[i].Contexte = nil
		}
		return &envRes{Jobs: l}, nil
	case "prendre":
		j, e := envoiLire(dev, q.ID)
		if e != nil {
			return nil, errors.New("Ce chapitre n'est plus sur le PC.")
		}
		p := j.Pages[q.I]
		if p.St != "ok" {
			return &envRes{V: p.V}, nil
		}
		b, e := os.ReadFile(filepath.Join(envoiDir(dev, q.ID), envoiNom(q.I, "r")+".jpg"))
		if e != nil {
			return nil, e
		}
		t, e := os.ReadFile(filepath.Join(envoiDir(dev, q.ID), envoiNom(q.I, "r")+".json"))
		return &envRes{B: b, Bulles: string(t), V: p.V}, e
	case "retirer":
		if !envoiOK(dev, q.ID) {
			return nil, errors.New("envoi inconnu")
		}
		envMu.Lock()
		defer envMu.Unlock()
		return &envRes{}, os.RemoveAll(envoiDir(dev, q.ID))
	}
	return nil, errors.New("demande inconnue")
}

// --- Les chapitres reçus laissent passer la lecture
var (
	envoiAvance    atomic.Int64 // dernière page finie, en millisecondes
	lectureOccupee = func() bool { return false }
	second         struct {
		sync.Mutex
		n       int
		arreter map[int]context.CancelFunc
	}
)

// cederEnvois arrête les traductions de chapitres reçus : elles seront redemandées plus tard
func cederEnvois() {
	second.Lock()
	defer second.Unlock()
	for _, f := range second.arreter {
		f()
	}
}

// enSecond : une demande venue de la page des chapitres reçus peut être arrêtée, et le dit
func enSecond(f http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Envois") == "" {
			f(w, r)
			return
		}
		ctx, fin := context.WithCancel(r.Context())
		defer fin()
		second.Lock()
		if second.arreter == nil {
			second.arreter = map[int]context.CancelFunc{}
		}
		second.n++
		n := second.n
		second.arreter[n] = fin
		second.Unlock()
		defer func() { second.Lock(); delete(second.arreter, n); second.Unlock() }()
		t := &tampon{code: 200, tete: http.Header{}}
		f(t, r.WithContext(ctx))
		if ctx.Err() != nil && r.Context().Err() == nil {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(502)
			json.NewEncoder(w).Encode(map[string]string{"kind": "interrompu", "msg": "La lecture passe devant."})
			return
		}
		for k, v := range t.tete {
			w.Header()[k] = v
		}
		w.WriteHeader(t.code)
		w.Write(t.b.Bytes())
	}
}

// tampon retient une réponse, le temps de savoir si elle vaut
type tampon struct {
	code int
	tete http.Header
	b    bytes.Buffer
}

func (t *tampon) Header() http.Header         { return t.tete }
func (t *tampon) WriteHeader(c int)           { t.code = c }
func (t *tampon) Write(b []byte) (int, error) { return t.b.Write(b) }

// recoller assemble les tranches d'une très longue image
func recoller(tranches [][]byte, w, h int) ([]byte, error) {
	if w < 1 || h < 1 || w > 20000 || h > 65500 {
		return nil, errors.New("image trop grande")
	}
	out, y := image.NewRGBA(image.Rect(0, 0, w, h)), 0
	for _, t := range tranches {
		m, e := jpeg.Decode(bytes.NewReader(t))
		if e != nil {
			return nil, e
		}
		r := m.Bounds()
		draw.Draw(out, image.Rect(0, y, w, y+r.Dy()), m, r.Min, draw.Src)
		y += r.Dy()
	}
	var b bytes.Buffer
	e := jpeg.Encode(&b, out, &jpeg.Options{Quality: 92})
	return b.Bytes(), e
}

// envoisRoutes : côté PC, pour la page cachée qui traduit
func envoisRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	fail := func(w http.ResponseWriter, e error) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(502)
		json.NewEncoder(w).Encode(map[string]string{"kind": "autre", "msg": e.Error()})
	}
	if mobile {
		envoisMobile(mux, auth, fail)
		return
	}
	ids := func(r *http.Request) (string, string, int) {
		q := r.URL.Query()
		i, _ := strconv.Atoi(q.Get("i"))
		return q.Get("d"), q.Get("j"), i
	}
	mux.HandleFunc("GET /api/envois", auth(func(w http.ResponseWriter, r *http.Request) {
		l := envois("")
		for i := range l {
			l[i].Contexte, l[i].Histoire = nil, nil
		}
		js(w, l)
	}))
	mux.HandleFunc("GET /api/envois/un", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, _ := ids(r)
		x, e := envoiLire(d, j)
		if e != nil {
			fail(w, e)
			return
		}
		js(w, x)
	}))
	mux.HandleFunc("GET /api/envois/page", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, i := ids(r)
		if !envoiOK(d, j) {
			fail(w, errors.New("envoi inconnu"))
			return
		}
		b, e := os.ReadFile(filepath.Join(envoiDir(d, j), envoiNom(i, "p")))
		if e != nil {
			fail(w, e)
			return
		}
		w.Header().Set("Content-Type", http.DetectContentType(b))
		w.Write(b)
	}))
	mux.HandleFunc("GET /api/envois/bulles", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, i := ids(r)
		if !envoiOK(d, j) {
			fail(w, errors.New("envoi inconnu"))
			return
		}
		b, e := os.ReadFile(filepath.Join(envoiDir(d, j), envoiNom(i, "r")+".json"))
		if e != nil {
			fail(w, e)
			return
		}
		js(w, string(b))
	}))
	mux.HandleFunc("PUT /api/envois/page", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, i := ids(r)
		var q struct {
			St       string
			Msg      string
			B64      []byte
			Tranches [][]byte
			W, H     int
			Bulles   string
		}
		if !envoiOK(d, j) || json.NewDecoder(io.LimitReader(r.Body, 2*maxEnvoi)).Decode(&q) != nil {
			fail(w, errors.New("page illisible"))
			return
		}
		if q.St == "ok" {
			var e error
			if len(q.Tranches) > 0 {
				q.B64, e = recoller(q.Tranches, q.W, q.H)
			}
			if _, x := envoiLire(d, j); e == nil && x != nil { // retiré entre-temps
				e = x
			}
			if e == nil {
				e = writeAtomic(envoiDir(d, j), envoiNom(i, "r")+".json", strings.NewReader(q.Bulles))
			}
			if e == nil {
				e = writeAtomic(envoiDir(d, j), envoiNom(i, "r")+".jpg", bytes.NewReader(q.B64))
			}
			if e != nil {
				fail(w, e)
				return
			}
		}
		e := envoiChanger(d, j, func(x *envoi) error {
			x.Pages[i] = pageEnvoi{St: q.St, V: x.Pages[i].V + 1, Msg: q.Msg}
			travaille()
			envoiAvance.Store(time.Now().UnixMilli())
			return nil
		})
		if e != nil {
			fail(w, e)
			return
		}
		js(w, true)
	}))
	mux.HandleFunc("PUT /api/envois/suivi", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, _ := ids(r)
		var q struct {
			Etape    string
			Fini     bool
			Erreur   string
			Histoire json.RawMessage
		}
		if json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&q) != nil {
			fail(w, errors.New("suivi illisible"))
			return
		}
		e := envoiChanger(d, j, func(x *envoi) error {
			x.Etape, x.Fini, x.Erreur = q.Etape, q.Fini, q.Erreur
			if len(q.Histoire) > 0 {
				x.Histoire = q.Histoire
			}
			return nil
		})
		if e != nil {
			fail(w, e)
			return
		}
		js(w, true)
	}))
	mux.HandleFunc("DELETE /api/envois", auth(func(w http.ResponseWriter, r *http.Request) {
		d, j, _ := ids(r)
		if envoiOK(d, j) {
			envMu.Lock()
			os.RemoveAll(envoiDir(d, j))
			envMu.Unlock()
		}
		js(w, true)
	}))
	// une page lue en direct sur l'iPad passe avant la file
	mux.HandleFunc("GET /api/envois/tour", auth(func(w http.ResponseWriter, r *http.Request) {
		for lectureOccupee() { // ce qui est lu sur ce PC aussi
			select {
			case <-time.After(300 * time.Millisecond):
			case <-r.Context().Done():
				return
			}
		}
		select {
		case linkBusy <- struct{}{}:
			<-linkBusy
			js(w, true)
		case <-r.Context().Done():
		}
	}))
}

// ---------- Relais entre appareils ----------
// Petits fichiers de synchronisation et pages traduites, échangés par le PC quand tout le monde est à la maison.
type relReq struct {
	Op string `json:"op"` // liste, lire, ecrire, retirer
	D  string `json:"d"`  // dossier
	N  string `json:"n,omitempty"`
	B  []byte `json:"b,omitempty"`
	// pages seulement
	J   bool   `json:"j,omitempty"`   // liste : les images, sans leurs bulles
	Dep int64  `json:"dep,omitempty"` // liste : ce qui a changé depuis, en millisecondes
	S   string `json:"s,omitempty"`   // écriture : série et chapitre
	C   string `json:"c,omitempty"`
}
type relFichier struct {
	N string `json:"n"`
	T int64  `json:"t"`
	S int64  `json:"s"`
}
type relRes struct {
	L []relFichier `json:"l,omitempty"`
	B []byte       `json:"b,omitempty"`
	G int64        `json:"g,omitempty"` // change quand des pages ont été retirées : la liste est à redemander en entier
	P string       `json:"p,omitempty"` // liaison utilisée, ajoutée par l'appareil : elle change avec le PC relié
}

var relNom = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,180}$`)

func relDossier(d string) (string, error) {
	if d != "synchro" {
		return "", errors.New("dossier inconnu")
	}
	return filepath.Join(confDir(), "relais", d), nil
}
func relServir(q relReq) (*relRes, error) {
	if q.D == "pages" {
		return laReserve().servir(q)
	}
	d, e := relDossier(q.D)
	if e != nil || (q.Op != "liste" && !relNom.MatchString(q.N)) {
		return nil, errors.New("nom refusé")
	}
	switch q.Op {
	case "liste":
		out := &relRes{L: []relFichier{}}
		l, _ := os.ReadDir(d)
		for _, x := range l {
			i, e := x.Info()
			if e != nil || !i.Mode().IsRegular() || !relNom.MatchString(x.Name()) || !strings.HasPrefix(x.Name(), q.N) {
				continue
			}
			out.L = append(out.L, relFichier{x.Name(), i.ModTime().UnixMilli(), i.Size()})
		}
		return out, nil
	case "lire":
		b, e := os.ReadFile(filepath.Join(d, q.N))
		if errors.Is(e, os.ErrNotExist) {
			return &relRes{}, nil
		}
		return &relRes{B: b}, e
	case "ecrire":
		return &relRes{}, writeAtomic(d, q.N, bytes.NewReader(q.B))
	case "retirer":
		os.Remove(filepath.Join(d, q.N))
		return &relRes{}, nil
	}
	return nil, errors.New("demande inconnue")
}

// ---------- Côté mobile ----------
// pcDemande parle au PC sans attendre une traduction en cours
func pcDemande(ctx context.Context, q linkReq) (*linkRes, error) {
	p := loadPC()
	if p == nil {
		return nil, errors.New("Aucun PC relié.")
	}
	c, stop := context.WithTimeout(ctx, 90*time.Second)
	defer stop()
	r, e := p.ask(c, p.Hosts[0], q)
	if e != nil {
		h, _, x := p.find(c, "")
		if x != nil {
			return nil, errPC
		}
		if r, e = p.ask(c, h, q); e != nil {
			// le PC répond à « bonjour », mais ne connaît pas cette demande
			return nil, errors.New("Mets Yomibulle à jour sur ton PC.")
		}
	}
	if r.Msg != "" {
		return nil, errors.New(r.Msg)
	}
	return r, nil
}
func envoisMobile(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc, fail func(http.ResponseWriter, error)) {
	mux.HandleFunc("POST /api/pc/envoi", auth(func(w http.ResponseWriter, r *http.Request) {
		u := r.URL.Query()
		q := envReq{Op: u.Get("op"), ID: u.Get("j")}
		q.I, _ = strconv.Atoi(u.Get("i"))
		b, e := io.ReadAll(io.LimitReader(r.Body, maxEnvoi))
		if e == nil && q.Op == "page" {
			q.B = b
		} else if e == nil && q.Op == "ouvrir" {
			q.Job = &envoi{}
			e = json.Unmarshal(b, q.Job)
		}
		if e != nil {
			fail(w, e)
			return
		}
		x, e := pcDemande(r.Context(), linkReq{Op: "envoi", E: &q})
		if e != nil {
			fail(w, e)
			return
		}
		if x.E == nil {
			x.E = &envRes{}
		}
		js(w, x.E)
	}))
	mux.HandleFunc("POST /api/pc/relais", auth(func(w http.ResponseWriter, r *http.Request) {
		u := r.URL.Query()
		q := relReq{Op: u.Get("op"), D: u.Get("d"), N: u.Get("n"), J: u.Get("j") != "", S: u.Get("s"), C: u.Get("c")}
		q.Dep, _ = strconv.ParseInt(u.Get("dep"), 10, 64)
		var e error
		if q.Op == "ecrire" {
			q.B, e = io.ReadAll(io.LimitReader(r.Body, maxEnvoi))
		}
		var x *linkRes
		if e == nil {
			x, e = pcDemande(r.Context(), linkReq{Op: "relais", R: &q})
		}
		if e != nil {
			fail(w, e)
			return
		}
		if x.R == nil {
			x.R = &relRes{}
		}
		if p := loadPC(); p != nil {
			x.R.P = p.ID
		}
		js(w, x.R)
	}))
}
