//go:build !ios && !android

package main

// Moteur sans navigateur : « --service » sert l'application, « --moteur » porte la page cachée qui traduit.
// Le moteur a son propre processus : s'il tombe, le service reste debout et le relance.
import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
)

// attenteMoteur : une seconde, puis le double à chaque panne de suite, une minute au plus
func attenteMoteur(pannes int) time.Duration {
	return min(time.Minute, time.Second<<min(pannes-1, 6))
}

// surveiller relance le moteur jusqu'à la fermeture de l'application
func surveiller(ctx context.Context, lancer func(context.Context) error, attente func(int) time.Duration) {
	for pannes := 1; ctx.Err() == nil; pannes++ {
		debut := time.Now()
		lancer(ctx)
		if time.Since(debut) > time.Minute { // il a bien marché : on repart de zéro
			pannes = 1
		}
		select {
		case <-ctx.Done():
		case <-time.After(attente(pannes)):
		}
	}
}

// lireAdresse prend l'adresse sur l'entrée, jamais dans la ligne de commande : elle contient le jeton.
// L'entrée se ferme avec le parent, même s'il est tué.
func lireAdresse(r io.Reader, parti func()) (string, error) {
	b := bufio.NewReader(r)
	l, e := b.ReadString('\n')
	if e != nil {
		return "", e
	}
	u := strings.TrimSpace(l)
	if !strings.HasPrefix(u, "http://127.0.0.1:") {
		return "", errors.New("adresse refusée")
	}
	go func() { io.Copy(io.Discard, b); parti() }()
	return u, nil
}

func lancerMoteur(adresse string) func(context.Context) error {
	return func(ctx context.Context) error {
		exe, e := os.Executable()
		if e != nil {
			return e
		}
		c := exec.CommandContext(ctx, exe, "--moteur")
		in, e := c.StdinPipe()
		if e != nil {
			return e
		}
		defer in.Close()
		if e = c.Start(); e != nil {
			return e
		}
		io.WriteString(in, adresse+"\n")
		return c.Wait()
	}
}

// options de la page : bulles cherchées par le processeur
func options() (o string) {
	if os.Getenv("YOMIBULLE_CPU") != "" {
		o += "&cpu=1"
	}
	return
}

var seul = os.Getenv("YOMIBULLE_SEUL") != "" // sans liaison ni chapitres reçus

// La page du lecteur ne démarre qu'à la première demande : ouvrir l'application pour la liaison ne coûte presque rien
var lecteurDemande = make(chan struct{})
var reveilleMoteur = sync.OnceFunc(func() { close(lecteurDemande) })

// service : sans fenêtre, jusqu'à ce que l'application ferme l'entrée. Un chapitre reçu en cours se termine d'abord.
func service(srv *http.Server, host, token string) {
	page := "http://" + host + "/relais.html?t=" + token + options()
	lect, finLect := context.WithCancel(context.Background())
	tout, finTout := context.WithCancel(context.Background())
	var partis sync.WaitGroup
	partis.Go(func() {
		select {
		case <-lecteurDemande:
			surveiller(lect, lancerMoteur(page+"&seul=1"), attenteMoteur)
		case <-lect.Done():
		}
	})
	if !seul {
		partis.Go(func() { garderLiaison(tout, 5*time.Second) })
		partis.Go(func() { garderEnvois(tout, lancerMoteur(page), 3*time.Second, 2*time.Minute) })
	}
	json.NewEncoder(os.Stdout).Encode(map[string]string{"adresse": "http://" + host, "jeton": token})
	io.Copy(io.Discard, os.Stdin)
	finLect()
	lise().vouloir(lecture{})
	if !seul {
		envoiAvance.CompareAndSwap(0, time.Now().UnixMilli())
		finirEnvois(envoisEnCours, func() time.Time { return time.UnixMilli(envoiAvance.Load()) }, resteEveille, time.Second)
	}
	finTout()
	partis.Wait()
	srv.Close()
	localFree()
}
