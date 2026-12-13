package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/acktier/pkg/trustednode"
	"github.com/ackwrap/acktier/pkg/types"
	"github.com/gin-gonic/gin"
)

func TestAckTierTrustedNodeAccess(t *testing.T) {
	for _, tc := range []struct {
		name, host, from, token string
		want                    int
	}{
		{"unauthenticated remote", "router.test", "192.0.2.1:12345", "", http.StatusForbidden},
		{"forged loopback host", "localhost", "192.0.2.1:12345", "", http.StatusForbidden},
		{"local", "127.0.0.1:8080", "127.0.0.1:12345", "", http.StatusOK},
		{"authenticated remote", "router.test", "192.0.2.1:12345", "test-token", http.StatusOK},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router := gin.New()
			router.Use(SecurityMiddleware(tc.token))
			RegisterAckTierTrustedNodeRoutes(router, nil)
			req := httptest.NewRequest(http.MethodGet, "http://"+tc.host+"/api/v1/acktier/trusted-node", nil)
			req.RemoteAddr = tc.from
			if tc.token != "" {
				req.Header.Set("Authorization", "Bearer "+tc.token)
			}
			res := httptest.NewRecorder()
			router.ServeHTTP(res, req)
			if res.Code != tc.want {
				t.Fatalf("status = %d, want %d; %s", res.Code, tc.want, res.Body.String())
			}
			if tc.want == http.StatusOK && res.Header().Get("Cache-Control") != "no-store" {
				t.Fatal("trusted node response must not be cached")
			}
		})
	}
}

func TestAckTierTrustedNodeReportsPairingAvailabilityWithoutGrantingAccess(t *testing.T) {
	router := gin.New()
	RegisterAckTierTrustedNodeRoutes(router, &service.AckTierTrustedNodeService{})
	for _, tc := range []struct{ method, path string }{
		{http.MethodGet, "/api/v1/acktier/trusted-node"},
		{http.MethodPost, "/api/v1/acktier/trusted-node/pair"},
		{http.MethodDelete, "/api/v1/acktier/trusted-node/requests/" + strings.Repeat("1", 64)},
	} {
		t.Run(tc.method, func(t *testing.T) {
			req := httptest.NewRequest(tc.method, "http://router.test"+tc.path, nil)
			res := httptest.NewRecorder()
			router.ServeHTTP(res, req)
			if res.Code != http.StatusForbidden {
				t.Fatalf("status = %d, want %d", res.Code, http.StatusForbidden)
			}
			var response struct {
				Error struct {
					Code    string
					Details map[string]bool
				}
			}
			if err := json.Unmarshal(res.Body.Bytes(), &response); err != nil {
				t.Fatal(err)
			}
			if response.Error.Code != "ACKTIER_TRUSTED_NODE_FORBIDDEN" ||
				len(response.Error.Details) != 1 || !response.Error.Details["supported"] {
				t.Fatalf("unexpected pairing availability response: %+v", response)
			}
		})
	}
}

func TestOpenWrtEnrollmentResetRequiresManagementAccessAndConfirmation(t *testing.T) {
	for _, tc := range []struct {
		name, from, token, body string
		want                    int
	}{
		{"remote", "192.0.2.1:12345", "", `{"confirm":true}`, http.StatusForbidden},
		{"local without confirmation", "127.0.0.1:12345", "", `{"confirm":false}`, http.StatusBadRequest},
		{"authenticated without confirmation", "192.0.2.1:12345", "test-token", `{}`, http.StatusBadRequest},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router := gin.New()
			router.Use(SecurityMiddleware(tc.token))
			router.DELETE("/api/v1/acktier/enrollment", ackTierEnrollmentDeleteHandlers(nil, &service.AckTierTrustedNodeService{})...)
			req := httptest.NewRequest(http.MethodDelete, "http://127.0.0.1/api/v1/acktier/enrollment", strings.NewReader(tc.body))
			req.RemoteAddr = tc.from
			req.Header.Set("Content-Type", "application/json")
			if tc.token != "" {
				req.Header.Set("Authorization", "Bearer "+tc.token)
			}
			res := httptest.NewRecorder()
			router.ServeHTTP(res, req)
			if res.Code != tc.want {
				t.Fatalf("status = %d, want %d: %s", res.Code, tc.want, res.Body.String())
			}
		})
	}
}

func TestAckTierTrustedNodeSupportedCrossPlatformAndNodesEndpointStripsEndpoints(t *testing.T) {
	p := paths.ForDataDir(filepath.Join(t.TempDir(), "trusted-node"))
	if err := p.EnsureDirs(); err != nil {
		t.Fatal(err)
	}
	mesh := service.NewSingboxService(p, nil, nil, nil)
	trustedSvc := service.NewAckTierTrustedNodeService(mesh)
	if trustedSvc == nil {
		t.Fatal("expected NewAckTierTrustedNodeService to be enabled across all platforms")
	}
	defer trustedSvc.Close()

	router := gin.New()
	router.Use(SecurityMiddleware("test-token"))
	RegisterAckTierTrustedNodeRoutes(router, trustedSvc)

	call := func(method, path string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://127.0.0.1"+path, nil)
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Authorization", "Bearer test-token")
		rec := httptest.NewRecorder()
		router.ServeHTTP(rec, req)
		return rec
	}

	statusRec := call(http.MethodGet, "/api/v1/acktier/trusted-node")
	if statusRec.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/acktier/trusted-node = %d: %s", statusRec.Code, statusRec.Body.String())
	}
	var statusBody struct {
		Supported bool `json:"supported"`
		Paired    bool `json:"paired"`
	}
	if err := json.Unmarshal(statusRec.Body.Bytes(), &statusBody); err != nil {
		t.Fatal(err)
	}
	if !statusBody.Supported || statusBody.Paired {
		t.Fatalf("expected supported=true paired=false, got %+v", statusBody)
	}

	// Unpaired /nodes returns 409 ACKTIER_TRUSTED_NODE_STATE.
	unpairedNodes := call(http.MethodGet, "/api/v1/acktier/trusted-node/nodes")
	if unpairedNodes.Code != http.StatusConflict {
		t.Fatalf("unpaired GET /nodes = %d, want 409: %s", unpairedNodes.Code, unpairedNodes.Body.String())
	}

	// Simulate paired state against a local controller stub and verify /nodes strips Endpoints.
	nodeKey, err := types.GeneratePrivateKey()
	if err != nil {
		t.Fatal(err)
	}
	center := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v1/trusted-node/challenge":
			_ = json.NewEncoder(w).Encode(map[string]any{"challenge": strings.Repeat("a", 64)})
		case "/api/v1/trusted-node/nodes":
			_ = json.NewEncoder(w).Encode([]types.PeerNode{{
				ID:        1,
				Name:      "mobile-peer",
				Hostname:  "mobile-peer",
				NodeKey:   nodeKey.Public(),
				IPv4:      netip.MustParseAddr("100.64.0.5"),
				Endpoints: []types.Endpoint{{Addr: "198.51.100.8:41641"}},
				Online:    true,
			}})
		default:
			http.NotFound(w, r)
		}
	}))
	defer center.Close()

	dir := p.AckTierTrustedNodeDir()
	if err := trustednode.Prepare(dir); err != nil {
		t.Fatal(err)
	}
	if err := trustednode.SaveConnection(dir, center.URL); err != nil {
		t.Fatal(err)
	}
	if _, err := trustedSvc.Status(); err != nil {
		t.Fatal(err)
	}
	// Mark publication present so Inspect reports paired=true.
	if err := writeTestPublicationMarker(dir); err != nil {
		t.Fatal(err)
	}

	nodesRec := call(http.MethodGet, "/api/v1/acktier/trusted-node/nodes")
	if nodesRec.Code != http.StatusOK {
		t.Fatalf("paired GET /nodes = %d: %s", nodesRec.Code, nodesRec.Body.String())
	}
	if strings.Contains(nodesRec.Body.String(), "198.51.100.8") {
		t.Fatalf("underlay endpoint leaked in /nodes response: %s", nodesRec.Body.String())
	}
	var nodesResp struct {
		OK    bool             `json:"ok"`
		Items []types.PeerNode `json:"items"`
	}
	if err := json.Unmarshal(nodesRec.Body.Bytes(), &nodesResp); err != nil {
		t.Fatal(err)
	}
	if !nodesResp.OK || len(nodesResp.Items) != 1 || nodesResp.Items[0].Name != "mobile-peer" || len(nodesResp.Items[0].Endpoints) != 0 {
		t.Fatalf("unexpected /nodes payload: %+v", nodesResp)
	}
}

func writeTestPublicationMarker(dir string) error {
	return os.WriteFile(filepath.Join(dir, trustednode.PublicationFile), []byte("{}\n"), 0o600)
}
