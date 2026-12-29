//go:build ios

// Lecture des bulles sur la puce IA : le moteur envoie les pixels ici, l'app native fait le calcul.
// Copié dans bullefr/ par ios.sh.
package main

/*
#include <stdlib.h>
typedef unsigned char *(*BulleVisionFn)(int kind, const unsigned char *data, long length, long *outLength);
static inline unsigned char *bulleCall(BulleVisionFn f, int kind, const unsigned char *data, long length, long *outLength) { return f(kind, data, length, outLength); }
*/
import "C"

import (
	"io"
	"net/http"
	"strings"
	"unsafe"
)

// BulleVision : à appeler juste après BulleStart.
//
//export BulleVision
func BulleVision(f C.BulleVisionFn) {
	mob.Lock()
	defer mob.Unlock()
	if mob.h == nil || f == nil {
		return
	}
	next, host := mob.h, mob.addr
	kinds := map[string]C.int{"pret": 0, "detecte": 1, "lit": 2}
	mob.h = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name, ok := strings.CutPrefix(r.URL.Path, "/api/vision/")
		if !ok {
			next.ServeHTTP(w, r)
			return
		}
		kind, known := kinds[name]
		// le type de contenu inhabituel empêche un site web de faire cette demande
		if !known || r.Host != host || r.Method != "POST" || r.Header.Get("Content-Type") != "application/x-bulle" {
			http.Error(w, "refusé", 403)
			return
		}
		b, e := io.ReadAll(io.LimitReader(r.Body, 64<<20))
		if e != nil || len(b) == 0 {
			http.Error(w, "illisible", 400)
			return
		}
		var n C.long
		out := C.bulleCall(f, kind, (*C.uchar)(unsafe.Pointer(&b[0])), C.long(len(b)), &n)
		if out == nil {
			http.Error(w, "calcul impossible", 500)
			return
		}
		defer C.free(unsafe.Pointer(out))
		w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Write(unsafe.Slice((*byte)(unsafe.Pointer(out)), int(n)))
	})
	mob.srv.Handler = mob.h
}
