package main

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

type whoamiResponse struct {
	App       string `json:"app"`
	Cluster   string `json:"cluster"`
	Namespace string `json:"namespace"`
	Pod       string `json:"pod"`
	Version   string `json:"version"`
}

type downstreamResult struct {
	Name   string          `json:"name"`
	URL    string          `json:"url"`
	Status int             `json:"status"`
	Body   json.RawMessage `json:"body,omitempty"`
	Error  string          `json:"error,omitempty"`
}

type checkoutResponse struct {
	Whoami      whoamiResponse     `json:"whoami"`
	Downstream  []downstreamResult `json:"downstream"`
	GeneratedAt string             `json:"generatedAt"`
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
		App:       getenv("APP_NAME", "checkout"),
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

func downstreams() map[string]string {
	result := map[string]string{}
	for _, item := range strings.Split(os.Getenv("DOWNSTREAMS"), ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		name, url, ok := strings.Cut(item, "=")
		if !ok {
			continue
		}
		result[strings.TrimSpace(name)] = strings.TrimSpace(url)
	}
	return result
}

func callDownstream(client *http.Client, name, url string) downstreamResult {
	return callDownstreamWithToken(client, name, url, "")
}

func callDownstreamWithToken(client *http.Client, name, url, bearerToken string) downstreamResult {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return downstreamResult{Name: name, URL: url, Error: err.Error()}
	}
	if bearerToken != "" {
		req.Header.Set("Authorization", bearerToken)
	}

	resp, err := client.Do(req)
	if err != nil {
		return downstreamResult{Name: name, URL: url, Error: err.Error()}
	}
	defer resp.Body.Close()

	var body json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return downstreamResult{Name: name, URL: url, Status: resp.StatusCode, Error: err.Error()}
	}

	return downstreamResult{Name: name, URL: url, Status: resp.StatusCode, Body: body}
}

func boolQuery(r *http.Request, key string, fallback bool) bool {
	value := strings.ToLower(strings.TrimSpace(r.URL.Query().Get(key)))
	if value == "" {
		return fallback
	}
	return value == "1" || value == "true" || value == "yes"
}

func authzDemoDownstreams(r *http.Request) map[string]string {
	customerID := strings.TrimSpace(r.URL.Query().Get("customer_id"))
	if customerID == "" {
		customerID = "c-456"
	}
	sku := strings.TrimSpace(r.URL.Query().Get("sku"))
	if sku == "" {
		sku = "SKU-LOCAL-DEMO"
	}
	return map[string]string{
		"pricing":   "http://pricing-east.pricing.svc.cluster.local:8080/price?sku=" + sku,
		"inventory": "http://inventory.inventory.svc.cluster.local:8080/stock?sku=" + sku + "&customer_id=" + customerID,
	}
}

func main() {
	client := &http.Client{Timeout: 3 * time.Second}

	http.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})

	http.HandleFunc("/whoami", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	http.HandleFunc("/checkout", func(w http.ResponseWriter, r *http.Request) {
		results := []downstreamResult{}
		for name, url := range downstreams() {
			results = append(results, callDownstream(client, name, url))
		}
		writeJSON(w, http.StatusOK, checkoutResponse{
			Whoami:      identity(),
			Downstream:  results,
			GeneratedAt: time.Now().UTC().Format(time.RFC3339),
		})
	})

	http.HandleFunc("/authz-demo", func(w http.ResponseWriter, r *http.Request) {
		authHeader := ""
		if boolQuery(r, "forward_token", true) {
			authHeader = r.Header.Get("Authorization")
		}

		results := []downstreamResult{}
		for name, url := range authzDemoDownstreams(r) {
			results = append(results, callDownstreamWithToken(client, name, url, authHeader))
		}
		writeJSON(w, http.StatusOK, checkoutResponse{
			Whoami:      identity(),
			Downstream:  results,
			GeneratedAt: time.Now().UTC().Format(time.RFC3339),
		})
	})

	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	addr := ":8080"
	log.Printf("starting checkout on %s", addr)
	log.Fatal(http.ListenAndServe(addr, nil))
}
