package service

import (
	"context"
	"encoding/json"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	boxapi "github.com/sagernet/sing-box/service/api"
	"github.com/sagernet/sing/common/auth"
)

type exposureControllerStub struct {
	list   func(context.Context) ([]string, error)
	upsert func(context.Context, string, netip.AddrPort, []auth.User, string) error
	remove func(context.Context, string) error
}

func (s exposureControllerStub) NodeExposureIDs(ctx context.Context) ([]string, error) {
	return s.list(ctx)
}

func (s exposureControllerStub) UpsertMixedNodeExposure(ctx context.Context, id string, listen netip.AddrPort, users []auth.User, outboundTag string) error {
	return s.upsert(ctx, id, listen, users, outboundTag)
}

func (s exposureControllerStub) DeleteNodeExposure(ctx context.Context, id string) error {
	return s.remove(ctx, id)
}

func TestCoreStartupExposureSyncReturnsListFailure(t *testing.T) {
	listErr := errors.New("controller not ready")
	controller := exposureControllerStub{list: func(context.Context) ([]string, error) {
		return nil, listErr
	}}
	if err := syncNodeExposureRuntime(t.Context(), controller, nil); !errors.Is(err, listErr) {
		t.Fatalf("sync error = %v, want %v", err, listErr)
	}
}

func TestCoreStartupExitCancelsInFlightExposureSync(t *testing.T) {
	requestStarted := make(chan struct{})
	controller := exposureControllerStub{list: func(ctx context.Context) ([]string, error) {
		close(requestStarted)
		<-ctx.Done()
		return nil, context.Cause(ctx)
	}}
	processExited := make(chan struct{})
	ctx, cancel := coreStartupContext(processExited)
	defer cancel()
	result := make(chan error, 1)
	go func() { result <- syncNodeExposureRuntime(ctx, controller, nil) }()
	select {
	case <-requestStarted:
	case <-time.After(time.Second):
		t.Fatal("exposure sync request did not start")
	}
	close(processExited)
	select {
	case err := <-result:
		if !errors.Is(err, errCoreExitedDuringStartup) {
			t.Fatalf("exposure sync error = %v, want instance exit", err)
		}
	case <-time.After(time.Second):
		t.Fatal("exposure sync was not canceled after instance exit")
	}
}

func TestExposureSyncHonorsStartupDeadline(t *testing.T) {
	controller := exposureControllerStub{list: func(ctx context.Context) ([]string, error) {
		<-ctx.Done()
		return nil, context.Cause(ctx)
	}}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Millisecond)
	defer cancel()
	if err := syncNodeExposureRuntime(ctx, controller, nil); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("exposure sync error = %v, want startup deadline", err)
	}
}

func TestLoadOrCreateCoreAPITokenPersistsProtectedSecret(t *testing.T) {
	configDir := t.TempDir()
	runtimePaths := &paths.Paths{ConfigDir: configDir}
	first, err := LoadOrCreateCoreAPIToken(runtimePaths)
	if err != nil {
		t.Fatal(err)
	}
	second, err := LoadOrCreateCoreAPIToken(runtimePaths)
	if err != nil {
		t.Fatal(err)
	}
	if first == "" || first != second || len(first) != coreAPITokenBytes*2 {
		t.Fatalf("persisted token mismatch: first=%d bytes second=%d bytes", len(first), len(second))
	}
	info, err := os.Stat(filepath.Join(configDir, "core-api-token"))
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" {
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("token permissions = %o", info.Mode().Perm())
		}
	}
}

func TestNodeExposureControllerSyncsDesiredState(t *testing.T) {
	var upserts, deletes int
	controller := exposureControllerStub{
		list: func(context.Context) ([]string, error) { return []string{"1", "99"}, nil },
		upsert: func(_ context.Context, id string, listen netip.AddrPort, users []auth.User, tag string) error {
			upserts++
			if id != "1" || listen.String() != "127.0.0.1:18080" || tag != "test-node-uid-1" ||
				len(users) != 1 || users[0].Username != "test-user" || users[0].Password != "test-password" {
				t.Fatal("invalid node exposure options")
			}
			return nil
		},
		remove: func(_ context.Context, id string) error {
			deletes++
			if id != "99" {
				t.Fatalf("unexpected stale exposure ID: %q", id)
			}
			return boxapi.ErrRuntimeNodeExposureNotFound // already removed
		},
	}
	item := model.NodeExposureWithNode{
		NodeExposure: model.NodeExposure{
			ID:          1,
			NodeUID:     "uid-1",
			InboundType: "mixed",
			Listen:      "127.0.0.1",
			ListenPort:  18080,
			Username:    "test-user",
			Password:    "test-password",
			Enabled:     true,
		},
		NodeName:    "test node",
		NodeType:    "socks",
		NodeExists:  true,
		NodeEnabled: true,
	}
	if err := syncNodeExposureRuntime(t.Context(), controller, []model.NodeExposureWithNode{item}); err != nil {
		t.Fatal(err)
	}
	if upserts != 1 || deletes != 1 {
		t.Fatalf("upserts = %d, deletes = %d", upserts, deletes)
	}
}

func TestRuntimeAPIServiceConfigAndRedaction(t *testing.T) {
	const secret = "runtime-test-secret"
	serviceConfig := singboxRuntimeAPIServiceConfig(secret)
	if serviceConfig["listen"] != "127.0.0.1" || serviceConfig["listen_port"] != 9097 || serviceConfig["secret"] != secret {
		t.Fatalf("service config = %+v", serviceConfig)
	}
	redacted := redactConfigAccessTokens(map[string]interface{}{"service": serviceConfig}).(map[string]interface{})
	redactedService := redacted["service"].(map[string]interface{})
	if redactedService["secret"] != "[REDACTED]" {
		t.Fatalf("redacted service config = %+v", redactedService)
	}
	if serviceConfig["secret"] != secret {
		t.Fatal("redaction mutated the source config")
	}
	encoded, err := json.Marshal(map[string]interface{}{"services": []map[string]interface{}{serviceConfig}})
	if err != nil {
		t.Fatal(err)
	}
	var decoded map[string]interface{}
	if err := json.Unmarshal(encoded, &decoded); err != nil {
		t.Fatal(err)
	}
	if !runtimeAPIServiceMatches(decoded["services"], secret) || runtimeAPIServiceMatches(decoded["services"], "wrong-secret") {
		t.Fatalf("runtime API service matching failed: %+v", decoded["services"])
	}
}

func TestNodeExposureReleasesRetiredClashPort(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.DB().Exec(`INSERT OR REPLACE INTO app_settings(key, value, updated_at) VALUES ('experimental.clash_api.port', '19091', 1)`); err != nil {
		t.Fatal(err)
	}
	ports := reservedNodeExposurePorts(db, "127.0.0.1:8080")
	if ports[9090] != "" || ports[19091] != "" || ports[singboxRuntimeAPIPort] == "" || ports[8080] == "" {
		t.Fatal("only the retired listener should be released")
	}
}

func TestNodeExposureRemovesInvalidBindingsBeforeRename(t *testing.T) {
	removed := map[string]bool{}
	controller := exposureControllerStub{
		list:   func(context.Context) ([]string, error) { return []string{"1", "2", "3"}, nil },
		remove: func(_ context.Context, id string) error { removed[id] = true; return nil },
		upsert: func(_ context.Context, id string, _ netip.AddrPort, _ []auth.User, tag string) error {
			if id != "1" || tag != "renamed-uid" || !removed["2"] || !removed["3"] || removed["1"] {
				t.Fatal("stale bindings during update")
			}
			return nil
		},
	}
	items := []model.NodeExposureWithNode{
		{NodeExposure: model.NodeExposure{ID: 1, Enabled: true, NodeUID: "uid", InboundType: "mixed", Listen: "127.0.0.1", ListenPort: 18080}, NodeExists: true, NodeEnabled: true, NodeName: "renamed"},
		{NodeExposure: model.NodeExposure{ID: 2, Enabled: true}, NodeExists: true},
		{NodeExposure: model.NodeExposure{ID: 3, Enabled: true}},
	}
	if err := syncNodeExposureRuntime(t.Context(), controller, items); err != nil || len(removed) != 2 {
		t.Fatalf("cleanup: %v", err)
	}
}
