package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"log"
	"math/big"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

const (
	defaultUserIssuer   = "http://mesh-token-issuer.authz-system.svc.cluster.local:8080/mesh-loop-user-idp"
	defaultGithubIssuer = "http://mesh-token-issuer.authz-system.svc.cluster.local:8080/mesh-loop-github-actions"
	activeKid           = "mesh-loop-demo-key"
	invalidKid          = "mesh-loop-invalid-key"
)

const activePrivateKeyPEM = `-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDgmNbCtGAd8lJ7
7lBIFgpYhW/3DzIi8OUr+KALGb2VDxQTdUXXVO9jx+4DcO1uxJo65QfzlUdwhYrW
HegxEQQxYH/DlkJgOOLvJKqs8kSWJCXcGwMkvKppFUElipW7XdkFsPZfu2le/o2g
7+/nghGv66w65HWXZKQWk5Q1efmlRQ6inZ4ctJYN5Og8KHBY/I+8yazA+WA3F595
z/Wuk+LW19OGTPEz1g/3d0WkLPirkEZKWYS7oWh0DAZ2TFGV15XCy8cxOKHGEmfQ
xntZhoCda51Uv4v5mrLvPPBN/7HQA3Oio4qPJXYwp628130ax8UsLQOt18LcGKb7
uYCH3v8xAgMBAAECggEABr24+BytRAeAyl425pD9yWt44WHBVnCOn60dfZ54SkaV
dUzi66GC8rwJRMJsEp6VRqZW60ysLssH+vZTFfztzanDhUbyZ1GxyFh8WcbxlXmQ
htdAjFwwIl8MUWXZVGeO0tzyv3Zq2q/EfQ5SkACUtWgQZ29HExlm05QlTHJvUn04
8XXeIx/sxwEU/UidMx24bMteNWqdAGN6+k4ZTv+9zMSKMvhE0CCTHiYyA9QGH4XX
R9Bd+RtZGE3Au44BkJIIxVd4KhtxY1TW0bQTZy4Ev07X8SxCVb+LlLFn7bNjwgLy
6lVJ0/9C+hFaZ0vku7sWQtCm11sbBkR4mW+ZMUgGmQKBgQDxXumDVb2b9OYAAJGA
Y9bEVH9UjB2XFbk/7tWhF+yv8p03gkhCNf+g0KdSa4oqFAGNjvi91GEQnxwlZ7NO
DFuwiOzUv/g2YBlChYVdxdZnnb8Ejk6bLjkJhBIJRlexQDdJonhP6qBNJiLjAZJ9
z/TaPu3XgRASdivz5CYsGYSbmQKBgQDuNarGlHtzKcD/QNo4CIGXCz4B7UqSNueO
w7dk50r9h/Bz9mEEVivzYy4s1vfaHrkMtZbNyyWoq3qIX0iQPZdgaGpG5thWQeuz
EfjKQEUZ4i3fskqXHOwALurxNe99UtuDrrRN/du0WcLQpPyqW1DmF3O909gLD3id
9KecOLR/WQKBgAR/NTCKN2chb+uOFyfiNE0iGeE0XxTChdoIFBjVPkak6YLwPXJm
WSXg3U0uzbss9j5x7HZ0734EyNx1iySoHEk0s9ze2rwAnFfd7vcpSW5SxQ1LrXE8
sjlYKZHcqqOVw7HugflTMLtfO4UpMVaAuloalAnQ0MDXTMhVdtSZgRv5AoGALfq5
7f63HXGPyTVRacNqkCchXunYnQRwCcSJX7ataOaWaSvDajzf2ujn/su3p6iKe4OJ
ikuOB1KiIjSSIxVgZMGC0hC47V1oC3aKmS9ypx5bUHRvpV91xktIGisZAQ2/RVmx
f+RiRhuVWQSfqJpbsS4RrzB24RupYoPY3nSrknECgYEA3zZq+K7dRqGf/YhCWv0S
oeJ5w6We+TifxVoHnyUq9jrsPxBdSQ1yhkIeHubQEjOd8HlhN/o61gCKHhspCAmH
J/cwTyNOoTYH18ojiaP4e1yP1QSi5/cDQB/sWBgzaaDprBi8G85EAZyf3Dsib+3c
ROu2oiy+hjD8P2iA4bBUtn4=
-----END PRIVATE KEY-----`

const invalidPrivateKeyPEM = `-----BEGIN PRIVATE KEY-----
MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQC83/QeUz+yt724
x9wIN7nVoFSoeTPEq2s2vyYi7RzzLWwuMc3X2V3bt+vxR9m0N/rFHHlJkoZjeiiv
8XwcWFqL+49z/UkURuCm3mO7S3C2nHYOWWGu8b4Ib8Om1dcItgXJt4InZzMoquf4
X9A8bvRncXionvqUWwN5jDkji3nrQbGGe7j4Q4VFg1/eKyaaXPEDFiEwmRm0gu/f
eitHZ9cRVf3a+QH1lXXwT39Ov1coGH3LWMAV0gMwf7GLIJRMTdhCckRchNw7FLHL
qndADBrGa6Izlw10KiyhXiMg9w0zA+ljIGYhzyyFN2bRFQkB9Lofihdeq0FhCBYC
mY83hZPvAgMBAAECggEAFcNabioag13PoxyIWnwNUjO8vYLlt6om2vKQkuKufMjF
l9cOSGpX+crKCY3FZJI0t4St5w/Wo1y+lnNlYSC/IjUU1QEg7BC0rxWd+UVakfga
VFHxQwbA5lj2euFV+z96EEGwYhjumKeEviZQKL6CM+8rv4Y+Cl0oW9eP9+wI2tYO
y+aZQPj31lwJrdeDabantQJF8CO5BfpCVaL72ROQDCM0e8Euj4Oqdv0tTW4EUjo1
ExeYWZSQsqW70DC+LRdxfYBakRUsSqOkBM2W5qQnWK1UrTITDNKTKzC5m6YSoqwI
ujgSiIxER3WtpRxTUzHSdZdGThbZad2Xu+pltXYMkQKBgQDiYnx7rLBP1m3YWzgA
692bA097gE9lrTcAf3jB2dg2GzhMdw3jS66ncUcuScnB/ewCw/EPyqMh8LBeT/x5
sz6S2XkHt3q1Ro8X3XYWFgdZigt2KSHeqiCfzA8UQ0RR51tZLXsOEbCKNOchwFY9
doEgWzTJJoX54faKAnjzlJxMfwKBgQDVlUd+Q2FqTsOf0oIDLh0cnew1+OoUynPX
pe56mLgvwrssgGOo0ZdpiP6Tv72SCaDVf9S7UoaFM7oFHBppsYgkCW4fqXBIJnFX
IaDJXdnE9CUA6yAIgIUM1S1EHHEkMUcv+WlQhBmoEbNf3vadUhY7utDxwptwhpPK
Fs1pauHAkQKBgGnSldQODkDTwHcxdMVhfC6Y5o+ZlAO4a4yNCbq8BUiNgsyjnldQ
qmzVE+v8TBalhqxoQYgbNhSIeTks9J1C/44PoHbN+stAF2WVfTynwXnGgMMUSSPX
rPZloerb4tTSbC4Mh4g1FqwUPLLXQLjsa0HfwJYCrv/285Lhwv5ByqorAoGAPzsE
gWLdUiWjUIt3pg1e3Pv71DauxhzxkqQzJ+RSkwEpfJE979qs4reF9qPLMZLcJJjF
l/dkj8ayiZS6VRQT4+dOzNzSuul2oH76JOM990r4MX9qalnyCcyKrCFndXmJQ7Co
9wdEuTcUTYuqowSMRH6YIRql/fg5hJifk1frIaECgYAbV74DeuW15fhT+Zpbiqw0
ZRSKBzqIYL/OYNWeop4dTXY2AuMx3ZVO9yhyc/b8+e8PJe2AfF578Hg35J/7yjxb
H7R8C9dNNQhnz8fKnhjyyh9EpgGbm1fMnpk2c9ZlWJsUUASGqqa56s8gvkVGDB4y
7MbHjcRnXb6o+pbluEoxZg==
-----END PRIVATE KEY-----`

type issuer struct {
	userIssuer   string
	githubIssuer string
	activeKey    *rsa.PrivateKey
	invalidKey   *rsa.PrivateKey
	startedAt    time.Time
}

type jwksResponse struct {
	Keys []jwk `json:"keys"`
}

type jwk struct {
	Kty string `json:"kty"`
	Use string `json:"use"`
	Kid string `json:"kid"`
	Alg string `json:"alg"`
	N   string `json:"n"`
	E   string `json:"e"`
}

type tokenResponse struct {
	Profile   string         `json:"profile"`
	Fixture   string         `json:"fixture"`
	Token     string         `json:"token"`
	Issuer    string         `json:"issuer"`
	Audiences []string       `json:"audiences"`
	Claims    map[string]any `json:"claims"`
}

func getenv(key, fallback string) string {
	value := strings.TrimSpace(os.Getenv(key))
	if value == "" {
		return fallback
	}
	return value
}

func mustParseRSAPrivateKey(rawPEM string) *rsa.PrivateKey {
	block, _ := pem.Decode([]byte(rawPEM))
	if block == nil {
		log.Fatal("decode demo RSA private key: missing PEM block")
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		log.Fatalf("parse demo RSA private key: %v", err)
	}
	rsaKey, ok := key.(*rsa.PrivateKey)
	if !ok {
		log.Fatal("parse demo RSA private key: key is not RSA")
	}
	return rsaKey
}

func main() {
	svc := &issuer{
		userIssuer:   getenv("USER_ISSUER", defaultUserIssuer),
		githubIssuer: getenv("GITHUB_ACTIONS_ISSUER", defaultGithubIssuer),
		activeKey:    mustParseRSAPrivateKey(activePrivateKeyPEM),
		invalidKey:   mustParseRSAPrivateKey(invalidPrivateKeyPEM),
		startedAt:    time.Now().UTC(),
	}

	http.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	http.HandleFunc("/.well-known/jwks.json", svc.handleJWKS)
	http.HandleFunc("/jwks.json", svc.handleJWKS)
	http.HandleFunc("/token", svc.handleToken)
	http.HandleFunc("/fixtures", svc.handleFixtures)
	http.HandleFunc("/", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{
			"service":       "mesh-token-issuer",
			"userIssuer":    svc.userIssuer,
			"githubIssuer":  svc.githubIssuer,
			"jwks":          "/.well-known/jwks.json",
			"tokenEndpoint": "/token?profile=user&fixture=valid",
			"startedAt":     svc.startedAt.Format(time.RFC3339),
		})
	})

	addr := ":8080"
	log.Printf("starting token issuer on %s", addr)
	log.Fatal(http.ListenAndServe(addr, nil))
}

func (svc *issuer) handleJWKS(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, jwksResponse{
		Keys: []jwk{publicJWK(activeKid, &svc.activeKey.PublicKey)},
	})
}

func (svc *issuer) handleFixtures(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string][]string{
		"user": {
			"valid",
			"expired",
			"not-yet-valid",
			"wrong-issuer",
			"wrong-audience",
			"wrong-signature",
			"missing-edge-scope",
			"missing-downstream-scope",
			"wrong-tenant",
		},
		"github-actions": {
			"valid",
			"expired",
			"not-yet-valid",
			"wrong-issuer",
			"wrong-audience",
			"wrong-signature",
			"wrong-repository-owner",
			"wrong-repository",
			"wrong-ref",
			"wrong-environment",
			"missing-machine-scope",
		},
	})
}

func (svc *issuer) handleToken(w http.ResponseWriter, r *http.Request) {
	profile := strings.TrimSpace(r.URL.Query().Get("profile"))
	fixture := strings.TrimSpace(r.URL.Query().Get("fixture"))
	if profile == "" {
		profile = "user"
	}
	if fixture == "" {
		fixture = "valid"
	}

	claims, signingKey, kid, err := svc.claims(profile, fixture, time.Now().UTC())
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}

	token, err := signJWT(claims, signingKey, kid)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
		return
	}

	writeJSON(w, http.StatusOK, tokenResponse{
		Profile:   profile,
		Fixture:   fixture,
		Token:     token,
		Issuer:    stringClaim(claims, "iss"),
		Audiences: stringSliceClaim(claims, "aud"),
		Claims:    stableClaims(claims),
	})
}

func (svc *issuer) claims(profile, fixture string, now time.Time) (map[string]any, *rsa.PrivateKey, string, error) {
	switch profile {
	case "user", "mesh-loop-user-idp":
		return svc.userClaims(fixture, now)
	case "github", "github-actions", "mesh-loop-github-actions":
		return svc.githubClaims(fixture, now)
	default:
		return nil, nil, "", errors.New("unsupported profile")
	}
}

func (svc *issuer) userClaims(fixture string, now time.Time) (map[string]any, *rsa.PrivateKey, string, error) {
	claims := map[string]any{
		"iss":          svc.userIssuer,
		"sub":          "user-123",
		"aud":          []string{"mesh-loop-checkout", "mesh-loop-pricing", "mesh-loop-inventory"},
		"scope":        "checkout:order pricing:read inventory:read",
		"scp":          []string{"checkout:order", "pricing:read", "inventory:read"},
		"groups":       []string{"commerce-users", "inventory-readers"},
		"tenant":       "commercial-bank",
		"customer_id":  "c-456",
		"entitlements": []string{"inventory:customer:read", "pricing:read"},
		"iat":          now.Add(-1 * time.Minute).Unix(),
		"nbf":          now.Add(-1 * time.Minute).Unix(),
		"exp":          now.Add(15 * time.Minute).Unix(),
	}
	key := svc.activeKey
	kid := activeKid

	switch fixture {
	case "valid":
	case "expired":
		claims["exp"] = now.Add(-30 * time.Minute).Unix()
	case "not-yet-valid":
		claims["nbf"] = now.Add(10 * time.Minute).Unix()
	case "wrong-issuer":
		claims["iss"] = "http://wrong-issuer.mesh-loop.local"
	case "wrong-audience":
		claims["aud"] = []string{"wrong-audience"}
	case "wrong-signature":
		key = svc.invalidKey
		kid = invalidKid
	case "missing-edge-scope":
		claims["scope"] = "pricing:read inventory:read"
		claims["scp"] = []string{"pricing:read", "inventory:read"}
	case "missing-downstream-scope":
		claims["scope"] = "checkout:order"
		claims["scp"] = []string{"checkout:order"}
	case "wrong-tenant":
		claims["tenant"] = "retail-bank"
		claims["customer_id"] = "c-999"
	default:
		return nil, nil, "", errors.New("unsupported user fixture")
	}
	return claims, key, kid, nil
}

func (svc *issuer) githubClaims(fixture string, now time.Time) (map[string]any, *rsa.PrivateKey, string, error) {
	claims := map[string]any{
		"iss":              svc.githubIssuer,
		"sub":              "repo:mesh-loop-labs/checkout:ref:refs/heads/main",
		"aud":              []string{"mesh-loop-ci"},
		"scope":            "deploy:pricing",
		"scp":              []string{"deploy:pricing"},
		"repository":       "mesh-loop-labs/checkout",
		"repository_owner": "mesh-loop-labs",
		"repository_id":    "10101",
		"ref":              "refs/heads/main",
		"workflow":         "deploy.yml",
		"job_workflow_ref": "mesh-loop-labs/checkout/.github/workflows/deploy.yml@refs/heads/main",
		"run_id":           "424242",
		"run_attempt":      "1",
		"actor":            "mesh-loop-bot",
		"environment":      "prod",
		"iat":              now.Add(-1 * time.Minute).Unix(),
		"nbf":              now.Add(-1 * time.Minute).Unix(),
		"exp":              now.Add(10 * time.Minute).Unix(),
	}
	key := svc.activeKey
	kid := activeKid

	switch fixture {
	case "valid":
	case "expired":
		claims["exp"] = now.Add(-30 * time.Minute).Unix()
	case "not-yet-valid":
		claims["nbf"] = now.Add(10 * time.Minute).Unix()
	case "wrong-issuer":
		claims["iss"] = "http://wrong-github-issuer.mesh-loop.local"
	case "wrong-audience":
		claims["aud"] = []string{"wrong-audience"}
	case "wrong-signature":
		key = svc.invalidKey
		kid = invalidKid
	case "wrong-repository-owner":
		claims["repository_owner"] = "other-org"
	case "wrong-repository":
		claims["repository"] = "mesh-loop-labs/other-repo"
		claims["sub"] = "repo:mesh-loop-labs/other-repo:ref:refs/heads/main"
	case "wrong-ref":
		claims["ref"] = "refs/heads/feature"
		claims["sub"] = "repo:mesh-loop-labs/checkout:ref:refs/heads/feature"
	case "wrong-environment":
		claims["environment"] = "dev"
	case "missing-machine-scope":
		claims["scope"] = ""
		claims["scp"] = []string{}
	default:
		return nil, nil, "", errors.New("unsupported github-actions fixture")
	}
	return claims, key, kid, nil
}

func publicJWK(kid string, pub *rsa.PublicKey) jwk {
	return jwk{
		Kty: "RSA",
		Use: "sig",
		Kid: kid,
		Alg: "RS256",
		N:   base64.RawURLEncoding.EncodeToString(pub.N.Bytes()),
		E:   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(pub.E)).Bytes()),
	}
}

func signJWT(claims map[string]any, key *rsa.PrivateKey, kid string) (string, error) {
	header := map[string]string{
		"alg": "RS256",
		"kid": kid,
		"typ": "JWT",
	}
	headerJSON, err := json.Marshal(header)
	if err != nil {
		return "", err
	}
	claimsJSON, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}

	unsigned := base64.RawURLEncoding.EncodeToString(headerJSON) + "." +
		base64.RawURLEncoding.EncodeToString(claimsJSON)
	hash := sha256.Sum256([]byte(unsigned))
	signature, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, hash[:])
	if err != nil {
		return "", err
	}
	return unsigned + "." + base64.RawURLEncoding.EncodeToString(signature), nil
}

func stringClaim(claims map[string]any, key string) string {
	value, _ := claims[key].(string)
	return value
}

func stringSliceClaim(claims map[string]any, key string) []string {
	switch value := claims[key].(type) {
	case []string:
		return append([]string{}, value...)
	case string:
		return []string{value}
	default:
		return nil
	}
}

func stableClaims(claims map[string]any) map[string]any {
	keys := make([]string, 0, len(claims))
	for key := range claims {
		keys = append(keys, key)
	}
	sort.Strings(keys)

	result := make(map[string]any, len(claims))
	for _, key := range keys {
		result[key] = claims[key]
	}
	return result
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(value); err != nil {
		log.Printf("write response: %v", err)
	}
}
