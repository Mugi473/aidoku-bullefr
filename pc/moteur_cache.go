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

// options de la page : seulement la lecture, sans les chapitres de l'iPad et de l'iPhone ; bulles cherchées par le processeur
func options() (o string) {
	if seul {
		o += "&seul=1"
	}
	if os.Getenv("YOMIBULLE_CPU") != "" {
		o += "&cpu=1"
	}
	return
}

var seul = os.Getenv("YOMIBULLE_SEUL") != ""

// service : sans fenêtre, jusqu'à ce que l'application ferme l'entrée
func service(srv *http.Server, host, token string) {
	ctx, fin := context.WithCancel(context.Background())
	json.NewEncoder(os.Stdout).Encode(map[string]string{"adresse": "http://" + host, "jeton": token})
	arrete := make(chan struct{})
	go func() {
		surveiller(ctx, lancerMoteur("http://"+host+"/relais.html?t="+token+options()), attenteMoteur)
		close(arrete)
	}()
	io.Copy(io.Discard, os.Stdin)
	fin()
	<-arrete
	srv.Close()
	localFree()
}
