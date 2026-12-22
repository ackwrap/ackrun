//go:build with_ai

package service

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

// Providers in a running plan keep this handle. Resolve the current policy at
// request time, independently of model selection, account and HTTP origin.
type aiNetwork struct {
	db             *store.Store
	core           *SingboxService
	policy         atomic.Pointer[map[string]model.AIExit]
	direct         http.Transport
	directOverride http.RoundTripper
}

// ConfigureNetwork supplies local egress dependencies before serving requests.
// A nil direct transport uses the gateway's own client without environment proxies.
func (a *AIGateway) ConfigureNetwork(core *SingboxService, direct http.RoundTripper) {
	a.network.core, a.network.directOverride = core, direct
}

// The caller holds the workspace mutex. No gateway or lifecycle locks are
// held during a network operation or while reading a streaming response.
func (n *aiNetwork) publish(w *model.AIWorkspace) {
	p := map[string]model.AIExit{"": w.Settings.NetworkExit}
	for _, provider := range w.Providers {
		if provider.NetworkExit.Mode != "" {
			p[provider.ID] = provider.NetworkExit
		}
	}
	n.policy.Store(&p)
}

func (a *AIGateway) saveNetworkExit(w *model.AIWorkspace, edit model.AIEdit) string {
	next, code := a.network.validate(edit.NetworkExit, edit.ID != "")
	if code != "" {
		return code
	}
	if edit.ID == "" {
		w.Settings.NetworkExit = next
		if err := a.db.SaveAISettings(w.Settings); err != nil {
			return "AI_STORE"
		}
	} else {
		p := aiProvider(w, edit.ID)
		if p == nil {
			return "AI_CHANGED"
		}
		p.NetworkExit = next
		if err := a.db.SaveAIProvider(*p, nil, nil); err != nil {
			return "AI_STORE"
		}
	}
	a.network.publish(w)
	a.network.direct.CloseIdleConnections()
	logging.Info("ai.network.update", "AI network exit changed (mode=%s, provider=%t)", edit.NetworkExit.Mode, edit.ID != "")
	a.emit("ai.gateway", map[string]any{"action": "network_exit"})
	return ""
}

// A running core is authoritative. In particular, never dial a remembered
// port from a stopped core, a draft or the desktop process environment.
type aiExitRuntime struct {
	core    *embeddedLibraryInstance
	config  []byte
	manager adapter.OutboundManager
	release func()
}

func (n *aiNetwork) runtime() *aiExitRuntime {
	svc := n.core
	if svc == nil || !svc.lifecycleMu.TryLock() {
		return nil
	}
	defer svc.lifecycleMu.Unlock()
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if run == nil || svc.closing.Load() {
		return nil
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok || core.Box == nil || core.ctx.Err() != nil {
		return nil
	}
	manager, release, _ := core.PinProbeOutbounds()
	return &aiExitRuntime{core: core, config: run.config, manager: manager, release: release}
}

func (r *aiExitRuntime) mixed(db *store.Store) *url.URL {
	mode := db.GetInboundMode()
	if mode != "mixed" && mode != "tun_mixed" {
		return nil
	}
	var config struct {
		Inbounds []struct {
			Type, Tag, Listen string
			Port              int `json:"listen_port"`
			Users             []struct{ Username, Password string }
		}
	}
	if json.Unmarshal(r.config, &config) != nil {
		return nil
	}
	for _, entry := range config.Inbounds {
		if entry.Type != "mixed" || entry.Tag != "mixed-in" || entry.Port < 1 || entry.Port > 65535 {
			continue
		}
		host, err := localExposureAddress(entry.Listen)
		if err != nil {
			return nil
		}
		u := &url.URL{Scheme: "http", Host: net.JoinHostPort(host, strconv.Itoa(entry.Port))}
		if len(entry.Users) > 0 {
			user := entry.Users[0]
			if user.Username == "" || user.Password == "" {
				return nil
			}
			u.User = url.UserPassword(user.Username, user.Password)
		}
		return u
	}
	return nil
}

// Use precisely the generator's UID mapping. A node with the same display
// name, a different UID or a group with a matching tag is not a substitute.
func (r *aiExitRuntime) node(tag string) adapter.Outbound {
	out, ok := r.core.lookupProbeOutbound(r.manager, tag)
	if !ok || !isUsableProxyOutbound(out) {
		return nil
	}
	if _, group := out.(adapter.OutboundGroup); group {
		return nil
	}
	return out
}

func (r *aiExitRuntime) group(name string) adapter.Outbound {
	out, ok := r.manager.Outbound(name)
	if !ok {
		return nil
	}
	if _, ok := out.(adapter.OutboundGroup); !ok {
		return nil
	}
	leaf := unwrapOutbound(out)
	if !isUsableProxyOutbound(leaf) {
		return nil
	}
	return leaf
}

func (r *aiExitRuntime) resolve(db *store.Store, exit model.AIExit) (adapter.Outbound, string) {
	switch exit.Mode {
	case "node":
		nodes, err := db.ListNodesByUIDs([]string{exit.NodeUID})
		if err != nil || len(nodes) != 1 || !nodes[0].Enabled {
			return nil, ""
		}
		return r.node(buildNodeOutboundTags(nodes)[exit.NodeUID]), nodes[0].Name
	case "group":
		return r.group(exit.Group), exit.Group
	}
	return nil, ""
}

func (n *aiNetwork) options() map[string]any {
	out := map[string]any{"running": false, "mixed": false}
	r := n.runtime()
	if r == nil {
		return out
	}
	defer r.release()
	out["running"] = true
	out["mixed"] = r.mixed(n.db) != nil
	var choices []map[string]string
	if nodes, err := n.db.ListEnabledNodes(); err == nil {
		tags := buildNodeOutboundTags(nodes)
		for _, v := range nodes {
			if r.node(tags[v.UID]) != nil {
				choices = append(choices, map[string]string{"uid": v.UID, "name": v.Name, "type": v.Type})
			}
		}
	}
	var groups []string
	for _, item := range r.manager.Outbounds() {
		if _, ok := item.(adapter.OutboundGroup); ok && r.group(item.Tag()) != nil {
			groups = append(groups, item.Tag())
		}
	}
	out["nodes"], out["groups"] = choices, groups
	return out
}

func (n *aiNetwork) validate(exit model.AIExit, provider bool) (model.AIExit, string) {
	var empty model.AIExit
	switch exit.Mode {
	case "direct":
		return model.AIExit{Mode: "direct"}, ""
	case "inherit":
		if provider {
			return empty, ""
		}
		return empty, "AI_INVALID"
	case "node":
		if !aiName(exit.NodeUID, 256) {
			return empty, "AI_INVALID"
		}
		exit.Group = ""
	case "group":
		if !aiName(exit.Group, 256) {
			return empty, "AI_INVALID"
		}
		exit.NodeUID = ""
	case "mixed":
	default:
		return empty, "AI_INVALID"
	}
	r := n.runtime()
	if r != nil {
		defer r.release()
	}
	if exit.Mode == "mixed" {
		if r == nil || r.mixed(n.db) == nil {
			return empty, "AI_MIXED_REQUIRED"
		}
		return model.AIExit{Mode: "mixed"}, ""
	}
	if r == nil {
		return empty, "AI_EXIT_UNAVAILABLE"
	}
	out, name := r.resolve(n.db, exit)
	if out == nil {
		return empty, "AI_EXIT_UNAVAILABLE"
	}
	exit.Name = name
	return exit, ""
}

type aiProviderTransport struct {
	network *aiNetwork
	id      string
}

func (n *aiNetwork) provider(id string) http.RoundTripper { return aiProviderTransport{n, id} }

type aiExitBody struct {
	io.ReadCloser
	release func()
}

func (b *aiExitBody) Close() error {
	defer b.release()
	return b.ReadCloser.Close()
}

func (t aiProviderTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	n := t.network
	p := n.policy.Load()
	if p == nil {
		return rejectAIExit(req)
	}
	exit, ok := (*p)[t.id]
	if !ok {
		exit = (*p)[""]
	}
	if exit.Mode == "" || exit.Mode == "direct" || gateway.IsLocalProvider(req.URL.Hostname()) {
		if n.directOverride != nil {
			return n.directOverride.RoundTrip(req)
		}
		return n.direct.RoundTrip(req)
	}
	r := n.runtime()
	if r == nil {
		return rejectAIExit(req)
	}
	// Each proxied request pins its own generation. No idle connection can
	// silently keep using an earlier selector member, port or credential.
	transport := n.direct.Clone()
	transport.DisableKeepAlives = true
	ctx, cancel := mergeProbeContext(req.Context(), r.core.ctx)
	release := sync.OnceFunc(func() { cancel(); transport.CloseIdleConnections(); r.release() })
	if exit.Mode == "mixed" {
		proxy := r.mixed(n.db)
		if proxy == nil {
			release()
			return rejectAIExit(req)
		}
		transport.Proxy = http.ProxyURL(proxy)
	} else {
		out, _ := r.resolve(n.db, exit)
		if out == nil {
			release()
			return rejectAIExit(req)
		}
		transport.DialContext = func(dialCtx context.Context, _ string, address string) (net.Conn, error) {
			dialCtx, stop := mergeProbeContext(dialCtx, ctx)
			defer stop()
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			return out.DialContext(dialCtx, N.NetworkTCP, M.ParseSocksaddr(address))
		}
	}
	res, err := transport.RoundTrip(req.WithContext(ctx))
	if err != nil {
		release()
		if req.Context().Err() != nil {
			return nil, req.Context().Err()
		}
		return nil, gateway.ErrExitUnavailable
	}
	res.Body = &aiExitBody{res.Body, release}
	return res, nil
}

func rejectAIExit(req *http.Request) (*http.Response, error) {
	if req.Body != nil {
		_ = req.Body.Close()
	}
	return nil, gateway.ErrExitUnavailable
}

func (n *aiNetwork) initTransport() {
	n.direct.ForceAttemptHTTP2 = true
	n.direct.IdleConnTimeout = time.Minute
	n.direct.TLSHandshakeTimeout = 10 * time.Second
	n.direct.ResponseHeaderTimeout = 2 * time.Minute
}
