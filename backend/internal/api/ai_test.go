//go:build with_ai

package api

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/handler"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/service"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/gin-gonic/gin"
)

func TestAIGatewayLifecycle(t *testing.T) {
	dir := t.TempDir()
	db, err := store.Open(filepath.Join(dir, "fixture.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var svc service.AIGateway
	svc.Configure(db, &paths.Paths{DataDir: dir})
	defer svc.Close()
	h := handler.AIHandler{Gateway: &svc}
	router := gin.New()
	router.POST("/start", requireLocalAI, h.Start)
	router.POST("/stop", requireLocalAI, h.Stop)
	router.POST("/providers/test", requireLocalAI, h.TestProvider)
	router.GET("/status", h.Status)
	call := func(path, body string, code int) model.AIStatus {
		t.Helper()
		method := "POST"
		if path == "/status" {
			method = "GET"
		}
		req := httptest.NewRequest(method, "http://127.0.0.1"+path, strings.NewReader(body))
		req.RemoteAddr = "127.0.0.1:12345"
		req.Header.Set("Content-Type", "application/json")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		if w.Code != code {
			t.Fatalf("%s got %d want %d", path, w.Code, code)
		}
		var status model.AIStatus
		if json.Unmarshal(w.Body.Bytes(), &status) != nil || strings.Contains(w.Body.String(), "fake-upstream") {
			t.Fatal("bad management response")
		}
		return status
	}
	release := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie") != "" {
			t.Error("unexpected cookie")
		}
		if r.URL.Path == "/v1/messages" {
			if r.Header.Get("X-Api-Key") != "fake-upstream" || r.Header.Get("Authorization") != "" {
				t.Error("wrong messages auth")
			}
			fmt.Fprint(w, `{"usage":{"input_tokens":5,"output_tokens":7}}`)
			return
		}
		if r.Header.Get("Authorization") != "Bearer fake-upstream" {
			t.Error("wrong upstream authorization")
		}
		switch r.URL.Path {
		case "/v1/models":
			fmt.Fprint(w, `{"data":[{"id":"m1"},{"id":"m2"}]}`)
		case "/v1/responses":
			w.Header().Set("Content-Type", "text/event-stream")
			fmt.Fprint(w, "data: first\n\n")
			w.(http.Flusher).Flush()
			select {
			case <-release:
				fmt.Fprint(w, "data: last\n\n")
			case <-r.Context().Done():
			}
		case "/v1/chat/completions":
			body, _ := io.ReadAll(r.Body)
			if strings.Contains(string(body), `"translate-probe"`) {
				w.Header().Set("Content-Type", "application/json")
				fmt.Fprint(w, `{"id":"c-1","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"translated"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":4}}`)
				return
			}
			http.Error(w, "fake-upstream", 429)
		default:
			http.Error(w, "fake-upstream", 429)
		}
	}))
	defer upstream.Close()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	for _, protocol := range []string{"openai", "anthropic"} {
		if code := svc.Edit(model.AIEdit{Action: "provider", APIKey: "fake-upstream", Provider: model.AIProvider{Name: protocol, Protocol: protocol, Enabled: true, BaseURL: upstream.URL + "/v1"}}); code != "" {
			t.Fatal(code)
		}
	}
	providers := svc.Status().Workspace.Providers
	// Directory probe works without starting the gateway and never leaks secrets.
	testReq := httptest.NewRequest("POST", "http://127.0.0.1/providers/test", strings.NewReader(fmt.Sprintf(`{"id":"%s"}`, providers[0].ID)))
	testReq.RemoteAddr = "127.0.0.1:12345"
	testReq.Header.Set("Content-Type", "application/json")
	testW := httptest.NewRecorder()
	router.ServeHTTP(testW, testReq)
	var testRes model.AIProviderTestResult
	if testW.Code != 200 || json.Unmarshal(testW.Body.Bytes(), &testRes) != nil || !testRes.OK || testRes.Kind != "directory" || testRes.ModelCount != 2 || strings.Contains(testW.Body.String(), "fake-upstream") {
		t.Fatalf("provider test got %d: %s", testW.Code, testW.Body.String())
	}
	cfg := fmt.Sprintf(`{"source":"%s","port":%d}`, providers[0].ID, port)
	call("/start", "{}", 400)
	call("/start", cfg, 409)
	ln.Close()
	s := call("/start", cfg, 200)
	if !s.Running || s.AccessKey == "" || call("/status", "", 200).AccessKey != "" {
		t.Fatal("access key visibility")
	}
	call("/start", cfg, 409)
	send := func(path, key string, code int) *http.Response {
		t.Helper()
		method := "POST"
		if path == "/models" {
			method = "GET"
		}
		req, _ := http.NewRequest(method, fmt.Sprintf("http://127.0.0.1:%d/v1%s", port, path), strings.NewReader("{}"))
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Cookie", "synthetic=1")
		res, err := (&http.Client{Timeout: 4 * time.Second}).Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { res.Body.Close() })
		if res.StatusCode != code {
			t.Fatalf("%s got %d", path, res.StatusCode)
		}
		return res
	}
	send("/models", "invalid", 401)
	send("/messages/count_tokens", s.AccessKey, 404)
	send("/models", s.AccessKey, 200)
	res := send("/responses", s.AccessKey, 200)
	reader := bufio.NewReader(res.Body)
	if line, _ := reader.ReadString('\n'); line != "data: first\n" {
		t.Fatal("first event")
	}
	close(release)
	if rest, _ := io.ReadAll(reader); string(rest) != "\ndata: last\n\n" {
		t.Fatal("remaining events")
	}
	data, _ := io.ReadAll(send("/chat/completions", s.AccessKey, 429).Body)
	if strings.Contains(string(data), "fake-upstream") {
		t.Fatal("unfiltered upstream error")
	}
	if status := call("/status", "", 200); status.Requests != 3 || status.Failed != 1 {
		t.Fatal("request counters")
	}
	msgReq, _ := http.NewRequest("POST", fmt.Sprintf("http://127.0.0.1:%d/v1/messages", port), strings.NewReader(`{"model":"m","messages":[{"role":"user","content":"translate-probe"}]}`))
	msgReq.Header.Set("X-Api-Key", s.AccessKey)
	msgRes, err := (&http.Client{Timeout: 4 * time.Second}).Do(msgReq)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { msgRes.Body.Close() })
	msgData, _ := io.ReadAll(msgRes.Body)
	if msgRes.StatusCode != 200 || !strings.Contains(string(msgData), `"translated"`) {
		t.Fatalf("cross-protocol /v1/messages got %d: %s", msgRes.StatusCode, msgData)
	}
	if status := call("/status", "", 200); status.Requests != 4 || status.Input != 3 || status.Output != 4 || status.Metered != 1 {
		t.Fatalf("cross-protocol counters: %+v", status)
	}
	call("/stop", "", 200)
	next := call("/start", strings.Replace(cfg, providers[0].ID, providers[1].ID, 1), 200)
	send("/messages", s.AccessKey, 401)
	io.ReadAll(send("/messages", next.AccessKey, 200).Body)
	if st := call("/status", "", 200); st.Input != 5 || st.Output != 7 || st.Metered != 1 || next.Instance == s.Instance {
		t.Fatal("per-instance usage")
	}
	svc.Close()
	call("/start", cfg, 503)
}
