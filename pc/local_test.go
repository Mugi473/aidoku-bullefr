package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// fauxOllama répond à la place de Gemma et note la longueur permise à chaque demande
func fauxOllama(t *testing.T, repond func(essai int) (texte, fin string)) *[]int {
	t.Helper()
	limites := &[]int{}
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var q struct {
			Options struct {
				N int `json:"num_predict"`
			}
		}
		json.NewDecoder(r.Body).Decode(&q)
		*limites = append(*limites, q.Options.N)
		texte, fin := repond(len(*limites))
		json.NewEncoder(w).Encode(map[string]any{"message": map[string]any{"content": texte}, "done_reason": fin})
	}))
	avant := testAPI
	testAPI = s.URL
	t.Cleanup(func() { testAPI = avant; s.Close() })
	return limites
}

const bonneReponse = `{"a_scene":"s","bulles":{"b000":"Salut !","b001":"Ça va ?"},"notes":""}`

func deuxBulles() trReq {
	return trReq{Model: "gemma4:12b-it-qat", Bubbles: []bubble{{ID: 0, EN: "Hey!"}, {ID: 1, EN: "How are you doing?"}}}
}

func TestGemmaQuiSEmballeEstCoupeTot(t *testing.T) {
	limites := fauxOllama(t, func(essai int) (string, string) {
		if essai == 1 {
			return `{"a_scene":"encore encore encore`, "length"
		}
		return bonneReponse, "stop"
	})
	r, e := localTranslate(context.Background(), deuxBulles(), "", "{}")
	if e != nil || len(r.T) != 2 {
		t.Fatalf("le second essai devait traduire la page : %v %v", r, e)
	}
	if (*limites)[0] > 1000 {
		t.Errorf("deux petites bulles : %d jetons permis, c'est plus d'un quart de la limite d'avant", (*limites)[0])
	}
	if (*limites)[1] <= (*limites)[0] {
		t.Errorf("le second essai doit avoir plus de place : %v", *limites)
	}
}

func TestUnePageBavardeGardeLaPlaceQuIlFaut(t *testing.T) {
	limites := fauxOllama(t, func(int) (string, string) { return bonneReponse, "stop" })
	q := deuxBulles()
	q.Bubbles[0].EN = strings.Repeat("You will never get away with this. ", 150)
	if _, e := localTranslate(context.Background(), q, "", "{}"); e != nil {
		t.Fatal(e)
	}
	if (*limites)[0] != 4096 {
		t.Errorf("une page très longue garde toute la place : %d", (*limites)[0])
	}
}
