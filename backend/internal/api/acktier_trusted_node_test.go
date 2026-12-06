package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/service"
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
