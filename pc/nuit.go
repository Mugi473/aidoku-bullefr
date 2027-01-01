package main

// Traductions de la nuit : le PC prend seul les CBZ pas encore lus du dossier iCloud de Yomibulle, et range les pages là où l'iPad et l'iPhone les cherchent.
import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const nuitDev = "00000000000000aa"
const nuitNom = "PC00NUIT" // à la place du nom d'un appareil dans les pages partagées

type nuitConf struct {
	On      bool     `json:"on"`
	Dossier string   `json:"dossier"`
	De      string   `json:"de"`
	A       string   `json:"a"`
	Model   string   `json:"model"`
	Series  []string `json:"series"` // vide : toutes
	Dormir  bool     `json:"dormir"`
}

func (c nuitConf) remplie() nuitConf {
	if c.De == "" {
		c.De = "23:00"
	}
	if c.A == "" {
		c.A = "07:00"
	}
	if c.Model == "" {
		c.Model = "gemma4:12b-it-qat"
	}
	return c
}

var nuitMu sync.Mutex
var nuitEtat struct {
	Msg     string `json:"msg"`
	Reste   int    `json:"reste"`
	Faits   int    `json:"faits"` // depuis le début de cette nuit
	Force   bool   `json:"force"` // lancée à la main
	Erreur  string `json:"erreur,omitempty"`
	dormi   bool
	essaiLe time.Time
}

func minutes(s string) int {
	h, m, _ := strings.Cut(s, ":")
	a, _ := strconv.Atoi(h)
	b, _ := strconv.Atoi(m)
	return a*60 + b
}

// dedans : l'heure est dans la plage, qui peut passer minuit
func (c nuitConf) dedans(t time.Time) bool {
	n, a, b := t.Hour()*60+t.Minute(), minutes(c.De), minutes(c.A)
	if a <= b {
		return n >= a && n < b
	}
	return n >= a || n < b
}

type nuitCBZ struct{ Serie, Nom, Chemin string }

// accents séparés de leur lettre (à la façon d'Apple), remis ensemble
var accents = func() *strings.Replacer {
	var l []string
	for _, x := range []struct{ signe, avant, apres string }{
		{"\u0300", "aeiouAEIOU", "àèìòùÀÈÌÒÙ"}, {"\u0301", "aeiouyAEIOUY", "áéíóúýÁÉÍÓÚÝ"}, {"\u0302", "aeiouAEIOU", "âêîôûÂÊÎÔÛ"},
		{"\u0303", "anoANO", "ãñõÃÑÕ"}, {"\u0308", "aeiouyAEIOU", "äëïöüÿÄËÏÖÜ"}, {"\u0327", "cC", "çÇ"}, {"\u0304", "aeiouAEIOU", "āēīōūĀĒĪŌŪ"},
	} {
		a, b := []rune(x.avant), []rune(x.apres)
		for i := range a {
			l = append(l, string(a[i])+x.signe, string(b[i]))
		}
	}
	return strings.NewReplacer(l...)
}()

func cle(s string) string { return strings.ToLower(strings.TrimSpace(accents.Replace(s))) }

// nuitLus : chapitres terminés, d'après les fichiers de chaque appareil (iCloud et relais)
func nuitLus(dossier string) map[string]bool {
	out := map[string]bool{}
	type rec struct {
		Source, Manga, Chapter string
		Date                   float64
		Completed              bool
		Removed                *bool
	}
	last := map[string]rec{}
	relais, _ := relDossier("synchro")
	for _, d := range []string{filepath.Join(dossier, "Yomibulle"), relais} {
		l, _ := filepath.Glob(filepath.Join(echappe(d), "avance-*.json"))
		for _, p := range l {
			b, e := os.ReadFile(p)
			var f struct{ Records []rec }
			if e != nil || json.Unmarshal(b, &f) != nil {
				continue
			}
			for _, r := range f.Records {
				k := cle(r.Manga) + "\x00" + cle(r.Chapter)
				if r.Source == "local" && (last[k].Date <= r.Date) {
					last[k] = r
				}
			}
		}
	}
	for k, r := range last {
		out[k] = r.Completed && (r.Removed == nil || !*r.Removed)
	}
	return out
}
func echappe(s string) string {
	return strings.NewReplacer("[", "[[]", "*", "[*]", "?", "[?]").Replace(s)
}

var nuitFaitsMu sync.Mutex

func nuitFaits() map[string]bool {
	m := map[string]bool{}
	if b, e := os.ReadFile(filepath.Join(confDir(), "nuit-faits.json")); e == nil {
		json.Unmarshal(b, &m)
	}
	return m
}
func nuitFait(k string) {
	nuitFaitsMu.Lock()
	defer nuitFaitsMu.Unlock()
	m := nuitFaits()
	m[k] = true
	b, _ := json.Marshal(m)
	writeAtomic(confDir(), "nuit-faits.json", bytes.NewReader(b))
}

// nuitSeries : séries du dossier, dans l'ordre
func nuitSeries(dossier string) []string {
	out := []string{}
	l, _ := os.ReadDir(dossier)
	for _, d := range l {
		if d.IsDir() && d.Name() != "Yomibulle" && !strings.HasPrefix(d.Name(), ".") {
			out = append(out, d.Name())
		}
	}
	return out
}

// nuitListe : CBZ à faire, les séries à la suite et les chapitres dans l'ordre
func nuitListe(c nuitConf) []nuitCBZ {
	lus, faits, out := nuitLus(c.Dossier), nuitFaits(), []nuitCBZ{}
	for _, s := range nuitSeries(c.Dossier) {
		if len(c.Series) > 0 && !slices.Contains(c.Series, s) {
			continue
		}
		l, _ := os.ReadDir(filepath.Join(c.Dossier, s))
		var noms []string
		for _, f := range l {
			if x := strings.ToLower(filepath.Ext(f.Name())); !f.IsDir() && (x == ".cbz" || x == ".zip") && !strings.HasPrefix(f.Name(), ".") {
				noms = append(noms, f.Name())
			}
		}
		slices.SortFunc(noms, func(a, b string) int { return strings.Compare(natural(a), natural(b)) })
		for _, n := range noms {
			if !lus[cle(s)+"\x00"+cle(n)] && !faits[cle(s)+"/"+cle(n)] {
				out = append(out, nuitCBZ{s, n, filepath.Join(c.Dossier, s, n)})
			}
		}
	}
	return out
}

var numChap = regexp.MustCompile(`(?i)(?:chapitre|chapter|chap|ch|c|#)[\s._-]*0*(\d+(?:\.\d+)?)`)
var numTome = regexp.MustCompile(`(?i)(?:tome|volume|vol|t|v)[\s._-]*0*(\d+(?:\.\d+)?)`)

// même nom que sur l'iPad : la mémoire de l'histoire suit d'un appareil à l'autre
func nomChap(s string) string {
	s = strings.TrimSuffix(s, filepath.Ext(s))
	for _, x := range []struct {
		r *regexp.Regexp
		t string
	}{{numChap, "Chapitre"}, {numTome, "Tome"}} {
		if m := x.r.FindStringSubmatch(s); m != nil {
			f, _ := strconv.ParseFloat(m[1], 64)
			return fmt.Sprintf("%s %05.1f", x.t, f)
		}
	}
	return s
}

// ---------- Ce que les appareils ont appris au PC sur une série ----------
type savoir struct {
	Mode     string          `json:"mode"`
	Contexte json.RawMessage `json:"contexte"`
}

func savoirNom(serie string) string {
	h := sha256.Sum256([]byte(cle(serie)))
	return hex.EncodeToString(h[:12]) + ".json"
}
func savoirLire(serie string) (s savoir) {
	if b, e := os.ReadFile(filepath.Join(confDir(), "series-recues", savoirNom(serie))); e == nil {
		json.Unmarshal(b, &s)
	}
	return
}
func savoirEcrire(serie string, s savoir) {
	b, _ := json.Marshal(s)
	writeAtomic(filepath.Join(confDir(), "series-recues"), savoirNom(serie), bytes.NewReader(b))
}

// savoirHistoire ajoute le résumé d'un chapitre fini ici
func savoirHistoire(j *envoi) {
	s := savoirLire(j.Serie)
	c := map[string]any{}
	json.Unmarshal(s.Contexte, &c)
	serie, _ := c["serie"].(map[string]any)
	if serie == nil {
		serie = map[string]any{}
	}
	h, _ := serie["histoire"].(map[string]any)
	if h == nil {
		h = map[string]any{}
	}
	var n any
	if len(j.Histoire) == 0 || json.Unmarshal(j.Histoire, &n) != nil {
		return
	}
	h[j.Chap], serie["histoire"], c["serie"] = n, h, serie
	s.Mode = j.Mode
	s.Contexte, _ = json.Marshal(c)
	savoirEcrire(j.Serie, s)
}

// nuitPreparer met un CBZ dans la file. Faux s'il n'y a rien à y faire.
func nuitPreparer(c nuitConf, x nuitCBZ) (bool, error) {
	z, e := zip.OpenReader(x.Chemin)
	if e != nil {
		return false, fmt.Errorf("« %s » est illisible, ou pas encore descendu d'iCloud.", x.Nom)
	}
	defer z.Close()
	var l []*zip.File
	for _, f := range z.File {
		b := filepath.Base(f.Name)
		switch strings.ToLower(filepath.Ext(b)) {
		case ".jpg", ".jpeg", ".png", ".webp", ".gif":
			if !strings.HasPrefix(b, ".") && !strings.HasPrefix(f.Name, "__MACOSX") {
				l = append(l, f)
			}
		}
	}
	if len(l) == 0 {
		return false, nil
	}
	slices.SortFunc(l, func(a, b *zip.File) int { return strings.Compare(natural(a.Name), natural(b.Name)) })
	h := sha256.Sum256([]byte(x.Serie + "\x00" + x.Nom + "\x00" + c.Model))
	s := savoirLire(x.Serie)
	j := &envoi{ID: hex.EncodeToString(h[:12]), Serie: x.Serie, Chap: nomChap(x.Nom), Mode: s.Mode, Model: c.Model, Total: len(l), Memoire: true, Relire: true, Resumer: true,
		Contexte: s.Contexte, Dev: nuitDev, Nom: "Cette nuit", Date: time.Now().UnixMilli(), Pages: map[int]pageEnvoi{}, Fichier: x.Nom, Hash: map[int]string{}}
	os.RemoveAll(envoiDir(j.Dev, j.ID))
	dejaLa := nuitPartagees(c.Dossier, x.Serie)
	hauts, connues := 0, 0
	for i, f := range l {
		r, e := f.Open()
		if e != nil {
			return false, e
		}
		b, e := io.ReadAll(io.LimitReader(r, maxEnvoi))
		r.Close()
		if e != nil {
			return false, e
		}
		if d, _, e := image.DecodeConfig(bytes.NewReader(b)); e == nil && d.Height > d.Width*2 {
			hauts++
		}
		q := sha256.Sum256(b)
		j.Hash[i+1] = hex.EncodeToString(q[:16])
		if dejaLa[j.Hash[i+1]] {
			connues++
		}
		if e = writeAtomic(envoiDir(j.Dev, j.ID), envoiNom(i+1, "p"), bytes.NewReader(b)); e != nil {
			return false, errors.New("Le PC n'a plus de place.")
		}
		j.Pages[i+1] = pageEnvoi{St: "recue"}
	}
	if connues == len(l) { // déjà traduit par l'iPad ou l'iPhone
		os.RemoveAll(envoiDir(j.Dev, j.ID))
		return false, nil
	}
	if j.Mode == "" {
		if j.Mode = "m"; hauts*2 > len(l) {
			j.Mode = "w"
		}
	}
	envMu.Lock()
	defer envMu.Unlock()
	return true, envoiEcrire(j)
}

// nuitPartagees : pages de la série déjà partagées, par contenu
func nuitPartagees(dossier, serie string) map[string]bool {
	out := map[string]bool{}
	relais, _ := relDossier("pages")
	for _, d := range []string{filepath.Join(dossier, "Yomibulle", "Traductions", dossierSerie(serie)), relais} {
		l, _ := os.ReadDir(d)
		for _, f := range l {
			if h, _, ok := strings.Cut(f.Name(), "-"); ok && strings.HasSuffix(f.Name(), ".jpg") {
				out[h] = true
			}
		}
	}
	return out
}

// même règle que l'app
func dossierSerie(s string) string {
	r := []rune(s)
	for i, c := range r {
		if strings.ContainsRune("/\\:?*\"<>|\n", c) {
			r[i] = '_'
		}
	}
	return strings.TrimSpace(string(r[:min(len(r), 80)]))
}

// nuitRanger dépose les pages finies dans le dossier iCloud et dans le relais
func nuitRanger(c nuitConf, j *envoi) error {
	relais, _ := relDossier("pages")
	sig := "nuit" + strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			return r
		}
		return -1
	}, j.Model)
	for i, p := range j.Pages {
		if p.St != "ok" && p.St != "vide" {
			continue
		}
		nom := fmt.Sprintf("%s-%s-3-%s", j.Hash[i], sig, nuitNom)
		var img, txt []byte
		if p.St == "ok" {
			var e error
			if img, e = os.ReadFile(filepath.Join(envoiDir(j.Dev, j.ID), envoiNom(i, "r")+".jpg")); e != nil {
				return e
			}
			txt, _ = os.ReadFile(filepath.Join(envoiDir(j.Dev, j.ID), envoiNom(i, "r")+".json"))
		}
		for _, d := range []string{relais, filepath.Join(c.Dossier, "Yomibulle", "Traductions", dossierSerie(j.Serie))} {
			if len(txt) > 0 {
				if e := writeAtomic(d, nom+".json", bytes.NewReader(txt)); e != nil {
					return e
				}
			}
			if e := writeAtomic(d, nom+".jpg", bytes.NewReader(img)); e != nil {
				return e
			}
		}
	}
	return nil
}

func nuitDire(msg, err string, reste int) {
	nuitMu.Lock()
	nuitEtat.Msg, nuitEtat.Erreur, nuitEtat.Reste = msg, err, reste
	nuitMu.Unlock()
}

// nuitPas : une étape. Un seul chapitre à la fois dans la file, pour pouvoir s'arrêter vite.
func nuitPas(now time.Time) {
	c := loadConf().Nuit.remplie()
	for _, j := range envois(nuitDev) {
		if !j.Fini {
			return
		}
		if e := nuitRanger(c, &j); e != nil {
			nuitDire("", "Les pages ne peuvent pas être rangées dans le dossier iCloud.", 0)
			return
		}
		savoirHistoire(&j)
		rate := 0
		for _, p := range j.Pages {
			if p.St == "err" {
				rate++
			}
		}
		if rate*2 < len(j.Pages) {
			nuitFait(cle(j.Serie) + "/" + cle(j.Fichier))
		}
		envMu.Lock()
		os.RemoveAll(envoiDir(j.Dev, j.ID))
		envMu.Unlock()
		nuitMu.Lock()
		nuitEtat.Faits++
		nuitMu.Unlock()
		if rate*2 >= len(j.Pages) {
			nuitMu.Lock()
			nuitEtat.Force, nuitEtat.essaiLe = false, now.Add(30*time.Minute)
			nuitMu.Unlock()
			nuitDire("", fmt.Sprintf("« %s » n'a pas pu être traduit. Nouvel essai plus tard.", j.Fichier), 0)
			return
		}
	}
	nuitMu.Lock()
	force, attends := nuitEtat.Force, now.Before(nuitEtat.essaiLe)
	nuitMu.Unlock()
	if (!force && (!c.On || !c.dedans(now))) || c.Dossier == "" {
		nuitMu.Lock()
		nuitEtat.Msg, nuitEtat.Faits, nuitEtat.dormi = "", 0, false
		nuitMu.Unlock()
		return
	}
	if attends {
		return
	}
	// un chapitre envoyé par un appareil passe avant
	for _, j := range envois("") {
		if !j.Fini && j.Dev != nuitDev {
			return
		}
	}
	l := nuitListe(c)
	err := ""
	for len(l) > 0 {
		x := l[0]
		ok, e := nuitPreparer(c, x)
		if ok {
			nuitDire(fmt.Sprintf("%s, %s", x.Serie, x.Nom), err, len(l))
			return
		}
		if e != nil {
			err = e.Error()
		} else {
			nuitFait(cle(x.Serie) + "/" + cle(x.Nom))
		}
		l = l[1:]
	}
	nuitMu.Lock()
	faits, dormi := nuitEtat.Faits, nuitEtat.dormi
	nuitEtat.Force = false
	nuitMu.Unlock()
	nuitDire(fmt.Sprintf("Terminé : %d chapitre(s) prêt(s).", faits), err, 0)
	if c.Dormir && faits > 0 && !dormi && !force {
		nuitMu.Lock()
		nuitEtat.dormi = true
		nuitMu.Unlock()
		if inactif() > 10*time.Minute {
			dormir()
		}
	}
}
func nuitBoucle() {
	for {
		time.Sleep(5 * time.Second)
		nuitPas(time.Now())
	}
}
func nuitRoutes(mux *http.ServeMux, auth func(http.HandlerFunc) http.HandlerFunc) {
	if mobile {
		return
	}
	mux.HandleFunc("GET /api/nuit", auth(func(w http.ResponseWriter, r *http.Request) {
		c := loadConf().Nuit.remplie()
		reste := 0
		if c.Dossier != "" {
			reste = len(nuitListe(c))
		}
		nuitMu.Lock()
		e := nuitEtat
		nuitMu.Unlock()
		js(w, map[string]any{"conf": c, "etat": e, "series": nuitSeries(c.Dossier), "afaire": reste, "propose": nuitDossier()})
	}))
	mux.HandleFunc("POST /api/nuit", auth(func(w http.ResponseWriter, r *http.Request) {
		nuitMu.Lock()
		nuitEtat.Force, nuitEtat.Erreur, nuitEtat.essaiLe = r.URL.Query().Get("go") == "1", "", time.Time{}
		nuitMu.Unlock()
		if r.URL.Query().Get("go") != "1" {
			// arrêtée à la main : pas de reprise avant la nuit prochaine
			nuitMu.Lock()
			nuitEtat.essaiLe, nuitEtat.Msg, nuitEtat.Reste = time.Now().Add(10*time.Hour), "Arrêté.", 0
			nuitMu.Unlock()
			envMu.Lock()
			os.RemoveAll(filepath.Join(envoisDir(), nuitDev))
			envMu.Unlock()
		}
		js(w, true)
	}))
}

// nuitDossier cherche le dossier de Yomibulle dans iCloud pour Windows
func nuitDossier() string {
	h, _ := os.UserHomeDir()
	l, _ := filepath.Glob(filepath.Join(echappe(h), "iCloudDrive", "*", "Yomibulle"))
	for _, d := range l {
		if i, e := os.Stat(d); e == nil && i.IsDir() {
			return filepath.Dir(d)
		}
	}
	return ""
}
