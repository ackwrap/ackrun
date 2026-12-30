package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"

	"github.com/ackwrap/ackrun/internal/protocol/tsubasa"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/experimental/clashapi"
	"github.com/sagernet/sing/common/json/badjson"
	singservice "github.com/sagernet/sing/service"
)

// sing-box's static display-name table doesn't know about locally registered
// outbounds. Only /proxies writes a single JSON document. Leave WebSockets alone.
func embeddedClashReads(ctx context.Context) http.Handler {
	next := clashapi.EmbeddedReadHandler(ctx)
	if next == nil {
		return nil
	}
	// The host registry follows policy changes. Box.Outbound() would retain
	// the very first policy and keep returning its obsolete tags after reload.
	outbounds := singservice.FromContext[adapter.OutboundManager](ctx)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/proxies" {
			w = clashProxyWriter{w, outbounds}
		}
		next.ServeHTTP(w, r)
	})
}

type clashProxyWriter struct {
	http.ResponseWriter
	outbounds adapter.OutboundManager
}

func (w clashProxyWriter) Write(p []byte) (int, error) {
	var response struct {
		Proxies badjson.TypedMap[string, map[string]json.RawMessage] `json:"proxies"`
	}
	if !bytes.Contains(p, []byte(`"Unknown"`)) || json.Unmarshal(p, &response) != nil {
		return w.ResponseWriter.Write(p)
	}
	changed := false
	for _, proxy := range response.Proxies.Entries() {
		if string(proxy.Value["type"]) != `"Unknown"` {
			continue
		}
		out, ok := w.outbounds.Outbound(proxy.Key)
		if ok && out.Type() == tsubasa.Type {
			proxy.Value["type"] = json.RawMessage(`"Tsubasa"`)
			changed = true
		}
	}
	if changed {
		if data, err := json.Marshal(response); err == nil {
			w.Header().Del("Content-Length")
			if _, err = w.ResponseWriter.Write(data); err != nil {
				return 0, err
			}
			return len(p), nil
		}
	}
	return w.ResponseWriter.Write(p)
}

// ClashReadHandler captures the current instance without holding a lifecycle
// lock during a stream. The core cancels that stream when the instance stops.
func (svc *SingboxService) ClashReadHandler() (http.Handler, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if svc.closing.Load() || run == nil {
		return nil, ErrCoreNotReady
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok || core.clashReads == nil {
		return nil, errors.New("The current core instance is not enabled")
	}
	return core.clashReads, nil
}
