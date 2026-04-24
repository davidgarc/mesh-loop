package main

import (
	"encoding/json"
	"log"
	"net/http"
	"os"
	"strings"
)

type whoamiResponse struct {
	App       string `json:"app"`
	Cluster   string `json:"cluster"`
	Namespace string `json:"namespace"`
	Pod       string `json:"pod"`
	Version   string `json:"version"`
}

type priceResponse struct {
	SKU      string         `json:"sku"`
	Price    string         `json:"price"`
	Currency string         `json:"currency"`
	ServedBy whoamiResponse `json:"servedBy"`
}

func getenv(key, fallback string) string {
	value := strings.TrimSpace(os.Getenv(key))
	if value == "" {
		return fallback
	}
	return value
}

func identity() whoamiResponse {
	return whoamiResponse{
		App:       getenv("APP_NAME", "pricing"),
		Cluster:   getenv("CLUSTER_NAME", "unknown"),
		Namespace: getenv("POD_NAMESPACE", "unknown"),
		Pod:       getenv("POD_NAME", "unknown"),
		Version:   getenv("APP_VERSION", "0.1.0"),
	}
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(value); err != nil {
		log.Printf("write response: %v", err)
	}
}

func main() {
	http.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})

	http.HandleFunc("/whoami", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	http.HandleFunc("/price", func(w http.ResponseWriter, r *http.Request) {
		sku := strings.TrimSpace(r.URL.Query().Get("sku"))
		if sku == "" {
			sku = "SKU-LOCAL-DEMO"
		}
		writeJSON(w, http.StatusOK, priceResponse{
			SKU:      sku,
			Price:    "42.00",
			Currency: "USD",
			ServedBy: identity(),
		})
	})

	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	addr := ":8080"
	log.Printf("starting pricing on %s", addr)
	log.Fatal(http.ListenAndServe(addr, nil))
}
