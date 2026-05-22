package main

import (
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"math/big"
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

type inventoryResponse struct {
	SKU       string         `json:"sku"`
	Available int            `json:"available"`
	ServedBy  whoamiResponse `json:"servedBy"`
	Customer  string         `json:"customer,omitempty"`
	Tenant    string         `json:"tenant,omitempty"`
	Subject   string         `json:"subject,omitempty"`
}

type jwksResponse struct {
	Keys []jwk `json:"keys"`
}

type jwk struct {
	Kty string `json:"kty"`
	Kid string `json:"kid"`
	Alg string `json:"alg"`
	N   string `json:"n"`
	E   string `json:"e"`
}

type jwtHeader struct {
	Alg string `json:"alg"`
	Kid string `json:"kid"`
}

type userClaims struct {
	Issuer      string   `json:"iss"`
	Subject     string   `json:"sub"`
	Audience    []string `json:"aud"`
	Scopes      []string `json:"scp"`
	Tenant      string   `json:"tenant"`
	CustomerID  string   `json:"customer_id"`
	ExpiresAt   int64    `json:"exp"`
	NotBefore   int64    `json:"nbf"`
	IssuedAt    int64    `json:"iat"`
	ScopeString string   `json:"scope"`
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
		App:       getenv("APP_NAME", "inventory"),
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

func bearerToken(r *http.Request) string {
	value := strings.TrimSpace(r.Header.Get("Authorization"))
	if value == "" {
		return ""
	}
	prefix := "Bearer "
	if !strings.HasPrefix(value, prefix) {
		return ""
	}
	return strings.TrimSpace(strings.TrimPrefix(value, prefix))
}

func authorizeCustomer(r *http.Request, customerID string) (*userClaims, error) {
	token := bearerToken(r)
	if token == "" {
		return nil, errors.New("missing bearer token")
	}
	claims, err := validateJWT(token)
	if err != nil {
		return nil, err
	}
	expectedTenant := getenv("EXPECTED_TENANT", "commercial-bank")
	if claims.Tenant != expectedTenant {
		return nil, errors.New("tenant claim does not match requested inventory tenant")
	}
	if claims.CustomerID != customerID {
		return nil, errors.New("customer_id claim does not match requested customer")
	}
	if !contains(claims.Scopes, "inventory:read") {
		return nil, errors.New("inventory:read scope is required")
	}
	return claims, nil
}

func validateJWT(token string) (*userClaims, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return nil, errors.New("invalid JWT shape")
	}

	headerBytes, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return nil, errors.New("invalid JWT header")
	}
	var header jwtHeader
	if err := json.Unmarshal(headerBytes, &header); err != nil {
		return nil, errors.New("invalid JWT header JSON")
	}
	if header.Alg != "RS256" {
		return nil, errors.New("unsupported JWT alg")
	}

	payloadBytes, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return nil, errors.New("invalid JWT payload")
	}
	claims, err := parseClaims(payloadBytes)
	if err != nil {
		return nil, err
	}
	if claims.Issuer != getenv("USER_TOKEN_ISSUER", "http://mesh-token-issuer.authz-system.svc.cluster.local:8080/mesh-loop-user-idp") {
		return nil, errors.New("unexpected issuer")
	}
	if !contains(claims.Audience, "mesh-loop-inventory") {
		return nil, errors.New("missing inventory audience")
	}
	now := time.Now().Unix()
	if claims.ExpiresAt <= now {
		return nil, errors.New("token is expired")
	}
	if claims.NotBefore > now {
		return nil, errors.New("token is not yet valid")
	}

	key, err := fetchPublicKey(header.Kid)
	if err != nil {
		return nil, err
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return nil, errors.New("invalid JWT signature encoding")
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if err := rsa.VerifyPKCS1v15(key, crypto.SHA256, digest[:], signature); err != nil {
		return nil, errors.New("invalid JWT signature")
	}
	return claims, nil
}

func parseClaims(payload []byte) (*userClaims, error) {
	var raw map[string]any
	if err := json.Unmarshal(payload, &raw); err != nil {
		return nil, errors.New("invalid JWT payload JSON")
	}

	claims := &userClaims{
		Issuer:      stringValue(raw["iss"]),
		Subject:     stringValue(raw["sub"]),
		Audience:    stringValues(raw["aud"]),
		Scopes:      stringValues(raw["scp"]),
		Tenant:      stringValue(raw["tenant"]),
		CustomerID:  stringValue(raw["customer_id"]),
		ExpiresAt:   int64Value(raw["exp"]),
		NotBefore:   int64Value(raw["nbf"]),
		IssuedAt:    int64Value(raw["iat"]),
		ScopeString: stringValue(raw["scope"]),
	}
	if len(claims.Scopes) == 0 && claims.ScopeString != "" {
		claims.Scopes = strings.Fields(claims.ScopeString)
	}
	return claims, nil
}

func fetchPublicKey(kid string) (*rsa.PublicKey, error) {
	jwksURL := getenv("JWKS_URL", "http://mesh-token-issuer.authz-system.svc.cluster.local:8080/.well-known/jwks.json")
	client := &http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get(jwksURL)
	if err != nil {
		return nil, errors.New("jwks fetch failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, errors.New("jwks fetch returned non-200")
	}
	var keys jwksResponse
	if err := json.NewDecoder(resp.Body).Decode(&keys); err != nil {
		return nil, errors.New("jwks decode failed")
	}
	for _, key := range keys.Keys {
		if key.Kid != kid {
			continue
		}
		if key.Kty != "RSA" || key.Alg != "RS256" {
			return nil, errors.New("unsupported jwk")
		}
		nBytes, err := base64.RawURLEncoding.DecodeString(key.N)
		if err != nil {
			return nil, errors.New("invalid jwk modulus")
		}
		eBytes, err := base64.RawURLEncoding.DecodeString(key.E)
		if err != nil {
			return nil, errors.New("invalid jwk exponent")
		}
		return &rsa.PublicKey{
			N: new(big.Int).SetBytes(nBytes),
			E: int(new(big.Int).SetBytes(eBytes).Int64()),
		}, nil
	}
	return nil, errors.New("signing key not found")
}

func stringValue(value any) string {
	text, _ := value.(string)
	return text
}

func int64Value(value any) int64 {
	switch typed := value.(type) {
	case float64:
		return int64(typed)
	case int64:
		return typed
	default:
		return 0
	}
}

func stringValues(value any) []string {
	switch typed := value.(type) {
	case string:
		if typed == "" {
			return nil
		}
		return []string{typed}
	case []any:
		result := make([]string, 0, len(typed))
		for _, item := range typed {
			if text, ok := item.(string); ok {
				result = append(result, text)
			}
		}
		return result
	default:
		return nil
	}
}

func contains(values []string, expected string) bool {
	for _, value := range values {
		if value == expected {
			return true
		}
	}
	return false
}

func main() {
	http.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})

	http.HandleFunc("/whoami", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	http.HandleFunc("/stock", func(w http.ResponseWriter, r *http.Request) {
		sku := strings.TrimSpace(r.URL.Query().Get("sku"))
		if sku == "" {
			sku = "SKU-LOCAL-DEMO"
		}
		customerID := strings.TrimSpace(r.URL.Query().Get("customer_id"))
		var claims *userClaims
		if customerID != "" {
			var err error
			claims, err = authorizeCustomer(r, customerID)
			if err != nil {
				log.Printf("inventory authorization denied: %v", err)
				writeJSON(w, http.StatusForbidden, map[string]string{
					"error":  "inventory authorization denied",
					"reason": err.Error(),
				})
				return
			}
		}
		response := inventoryResponse{
			SKU:       sku,
			Available: 17,
			ServedBy:  identity(),
		}
		if claims != nil {
			response.Customer = claims.CustomerID
			response.Tenant = claims.Tenant
			response.Subject = claims.Subject
		}
		writeJSON(w, http.StatusOK, inventoryResponse{
			SKU:       response.SKU,
			Available: response.Available,
			ServedBy:  response.ServedBy,
			Customer:  response.Customer,
			Tenant:    response.Tenant,
			Subject:   response.Subject,
		})
	})

	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, identity())
	})

	addr := ":8080"
	log.Printf("starting inventory on %s", addr)
	log.Fatal(http.ListenAndServe(addr, nil))
}
