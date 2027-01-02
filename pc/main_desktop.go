//go:build !ios && !android

package main

import (
	"crypto/rand"
	"encoding/hex"
	"net"
	"net/http"
	"os"
	"time"
)

func main() {
	mode := ""
	if len(os.Args) > 1 {
		mode = os.Args[1]
	}
	if mode == "--moteur" {
		moteur()
		return
	}
	b := make([]byte, 16)
	rand.Read(b)
	token := hex.EncodeToString(b)
	if t := os.Getenv("BULLEFR_TEST_TOKEN"); t != "" {
		token = t
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	host := l.Addr().String()
	lastSeen.Store(time.Now().Add(60 * time.Second).Unix())
	srv := &http.Server{Handler: handler(token, host)}
	if !seul && mode != "--service" {
		linkStart()
	}
	go eveil()
	go srv.Serve(l)
	if mode == "--service" {
		service(srv, host, token)
		return
	}
	open("http://" + host + "/?t=" + token)
	for { // s'arrête quelques secondes après la fermeture de la fenêtre
		time.Sleep(2 * time.Second)
		if alive.Load() == 0 && time.Now().Unix()-lastSeen.Load() > 12 {
			localFree()
			return
		}
	}
}
