package api

import (
	"net/http"
	"net/http/httptest"
	"testing"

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
