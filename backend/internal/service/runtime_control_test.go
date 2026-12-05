package service

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestMixedInboundPort(t *testing.T) {
	data := []byte(`{"inbounds":[{"type":"tun"},{"type":"mixed","listen_port":8888}]}`)
	if got := mixedInboundPort(data); got != 8888 {
		t.Fatalf("mixedInboundPort() = %d, want 8888", got)
	}
}

func TestEmbeddedRuntimeStateIncludesUptime(t *testing.T) {
	svc := &SingboxService{
		embeddedRun:   &embeddedRun{},
		coreStartedAt: time.Now().Add(-3 * time.Second),
	}

	status, uptimeSeconds, _ := svc.embeddedRuntimeStatus()
	if status != model.RuntimeRunning {
		t.Fatalf("embedded runtime status = %s, want running", status)
	}
	if uptimeSeconds < 2 || uptimeSeconds > 5 {
		t.Fatalf("embedded runtime uptime = %d, want about 3 seconds", uptimeSeconds)
	}
}

func TestRequestClashAPIAuthenticatesCoreCheck(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/version" {
			t.Errorf("request = %s %s, want GET /version", r.Method, r.URL.Path)
		}
		if got := r.Header.Get("Authorization"); got != "Bearer test-secret" {
			t.Errorf("authorization = %q", got)
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()

	if err := requestClashAPI(http.MethodGet, server.URL+"/version", "test-secret"); err != nil {
		t.Fatal(err)
	}
}

func TestRequestClashAPIRejectsFailureStatus(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer server.Close()

	if err := requestClashAPI(http.MethodGet, server.URL+"/version", "bad-secret"); err == nil {
		t.Fatal("requestClashAPI() error = nil, want HTTP status error")
	}
}

func TestCleanLogLineRemovesANSIColorCodes(t *testing.T) {
	got := cleanLogLine("\x1b[31mFATAL\x1b[0m TLS required")
	if got != "FATAL TLS required" {
		t.Fatalf("cleanLogLine() = %q", got)
	}
}

func TestCleanLogLineRedactsAPIAccessToken(t *testing.T) {
	got := cleanLogLine(`FATAL fetch http://127.0.0.1:8080/api/v1/rules/content?access_token=secret-value&v=1 failed`)
	if strings.Contains(got, "secret-value") || !strings.Contains(got, "access_token=[REDACTED]") {
		t.Fatalf("cleanLogLine() did not redact token: %q", got)
	}
}
