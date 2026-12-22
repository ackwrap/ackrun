//go:build with_ai

package service

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/netip"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	C "github.com/sagernet/sing-box/constant"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

// A hot reload can replace the outbound manager without replacing the Box.
// The applied config also changes on an in-place listener/rule reload.
type aiGeneration struct {
	core    *embeddedLibraryInstance
	manager adapter.OutboundManager
	config  *byte
}

func (r *aiExitRuntime) generation() aiGeneration {
	g := aiGeneration{core: r.core, manager: r.manager}
	if len(r.config) != 0 {
		g.config = &r.config[0]
	}
	return g
}

type aiPooledTransport struct {
	leaf      adapter.Outbound
	transport *http.Transport
}

type aiTransportPool struct {
	mu         sync.Mutex
	generation aiGeneration
	stop       func() bool
	byProvider map[string]aiPooledTransport
	names      map[string]string
}

func (p *aiTransportPool) clear() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.resetLocked()
}

func (p *aiTransportPool) resetLocked() {
	if p.stop != nil {
		p.stop()
		p.stop = nil
	}
	for _, entry := range p.byProvider {
		entry.transport.CloseIdleConnections()
	}
	p.generation = aiGeneration{}
	p.byProvider, p.names = nil, nil
}

func (p *aiTransportPool) useLocked(g aiGeneration) {
	if p.generation == g {
		return
	}
	p.resetLocked()
	p.generation = g
	p.byProvider = make(map[string]aiPooledTransport)
	p.stop = context.AfterFunc(g.core.ctx, func() {
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.generation == g {
			p.resetLocked()
		}
	})
}

// Only cache explicit proxy leaves. A Mixed connection has already matched
// routing rules, so reusing it could bypass a subsequent rule/selector change.
func (n *aiNetwork) pooled(id string, g aiGeneration, leaf adapter.Outbound) *http.Transport {
	p := &n.pool
	p.mu.Lock()
	defer p.mu.Unlock()
	p.useLocked(g)
	if old, ok := p.byProvider[id]; ok {
		if old.leaf == leaf {
			return old.transport
		}
		old.transport.CloseIdleConnections()
	}
	tr := n.direct.Clone()
	tr.DialContext = func(ctx context.Context, _ string, address string) (net.Conn, error) {
		// The HTTP transport may run a dial after its caller has returned.
		// Give the dial its own lease, never capture the first request context.
		if g.core.ctx.Err() != nil {
			return nil, gateway.ErrExitUnavailable
		}
		manager, release, _ := g.core.PinProbeOutbounds()
		defer release()
		if manager != g.manager {
			return nil, gateway.ErrExitUnavailable
		}
		dial, stop := mergeProbeContext(ctx, g.core.ctx)
		defer stop()
		dial, cancel := context.WithTimeout(dial, 30*time.Second)
		defer cancel()
		return leaf.DialContext(dial, N.NetworkTCP, M.ParseSocksaddr(address))
	}
	p.byProvider[id] = aiPooledTransport{leaf, tr}
	return tr
}

// Map only managed tags to display names. Never expose an arbitrary outbound
// tag (or the UID embedded in one) as a node name.
func (p *aiTransportPool) nodeName(g aiGeneration, db *store.Store, tag string) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.useLocked(g)
	if p.names == nil {
		nodes, err := db.ListEnabledNodes()
		if err != nil {
			return ""
		}
		tags := buildNodeOutboundTags(nodes)
		p.names = make(map[string]string, len(nodes))
		for _, v := range nodes {
			p.names[tags[v.UID]] = v.Name
		}
	}
	return p.names[tag]
}

type aiExitBody struct {
	io.ReadCloser
	release func()
	trace   *model.AINetworkTrace
}

func (b *aiExitBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if err != nil && err != io.EOF {
		code := aiNetworkCode(err)
		if b.trace != nil {
			b.trace.Error = code
		}
		if !errors.Is(err, context.Canceled) && !errors.Is(err, context.DeadlineExceeded) {
			err = gateway.NetworkError(code)
		}
	}
	return n, err
}

func (b *aiExitBody) Close() error {
	defer b.release()
	return b.ReadCloser.Close()
}

func aiNetworkCode(err error) string {
	if code := gateway.NetworkErrorCode(err); code != "" {
		return code
	}
	switch summarizeCheckupError(err) {
	case "timeout":
		return "AI_NETWORK_TIMEOUT"
	case "tls_certificate":
		return "AI_NETWORK_CERTIFICATE"
	case "tls_handshake":
		return "AI_NETWORK_TLS"
	case "dns_failed":
		return "AI_NETWORK_DNS"
	case "connection_reset", "connection_closed":
		return "AI_NETWORK_CLOSED"
	case "connection_refused", "network_unreachable", "unsupported_address_family":
		return "AI_NETWORK_CONNECT"
	}
	return "AI_NETWORK_FAILED"
}

func (t aiProviderTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	n := t.network
	exit, ok := t.exit()
	trace := gateway.NetworkTrace(req.Context())
	if exit.Mode == "" {
		exit.Mode = "direct"
	}
	if trace != nil {
		*trace = model.AINetworkTrace{Mode: exit.Mode, Name: exit.Name, Group: exit.Group}
	}
	reject := func() (*http.Response, error) {
		if trace != nil {
			trace.Error = "AI_EXIT_UNAVAILABLE"
		}
		return rejectAIExit(req)
	}
	if !ok {
		return reject()
	}
	ctx := req.Context()
	local := gateway.IsLocalProvider(req.URL.Hostname())
	var rt http.RoundTripper = &n.direct
	var r *aiExitRuntime
	var leaf adapter.Outbound
	var node string
	release := func() {}
	if local || exit.Mode == "direct" {
		if n.directOverride != nil {
			rt = n.directOverride
		}
	} else {
		r = n.runtime(ctx)
		if r == nil {
			if ctx.Err() != nil {
				if trace != nil {
					trace.Error = aiNetworkCode(ctx.Err())
				}
				if req.Body != nil {
					_ = req.Body.Close()
				}
				return nil, ctx.Err()
			}
			return reject()
		}
		var cancel func()
		ctx, cancel = mergeProbeContext(ctx, r.core.ctx)
		var mixed *http.Transport
		release = sync.OnceFunc(func() {
			cancel()
			if mixed != nil {
				mixed.CloseIdleConnections()
			}
			r.release()
		})
		if exit.Mode == "mixed" {
			proxy := r.mixed(n.db)
			if proxy == nil {
				release()
				return reject()
			}
			mixed = n.direct.Clone()
			mixed.DisableKeepAlives = true
			mixed.Proxy = http.ProxyURL(proxy)
			rt = mixed
		} else {
			leaf, node = r.resolve(n.db, exit)
			if leaf == nil {
				release()
				return reject()
			}
			rt = n.pooled(t.id, r.generation(), leaf)
		}
	}
	start := time.Now()
	type connection struct {
		elapsed int64
		reused  bool
		local   netip.AddrPort
	}
	var got atomic.Pointer[connection]
	if trace != nil {
		ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
			GotConn: func(info httptrace.GotConnInfo) {
				c := &connection{elapsed: time.Since(start).Milliseconds(), reused: info.Reused}
				if addr, ok := info.Conn.LocalAddr().(*net.TCPAddr); ok {
					c.local = addr.AddrPort()
				}
				got.Store(c)
			},
		})
	}
	res, err := rt.RoundTrip(req.WithContext(ctx))
	if trace != nil {
		c := got.Load()
		if c != nil {
			trace.ConnectMS, trace.Reused = &c.elapsed, c.reused
		}
		if c != nil || err == nil {
			switch {
			case local:
				trace.Actual = "local"
			case exit.Mode == "direct":
				trace.Actual = "direct"
			case exit.Mode == "mixed":
				if c != nil {
					n.observeMixed(r, trace, c.local, start)
				}
			case leaf != nil:
				trace.Actual = "node"
				if exit.Mode == "group" {
					trace.ActualGroup = exit.Group
					node = n.pool.nodeName(r.generation(), n.db, leaf.Tag())
				}
				trace.Node = node
			}
		}
	}
	if err != nil {
		if req.Context().Err() != nil {
			err = req.Context().Err()
		} else if r != nil && r.core.ctx.Err() != nil {
			err = gateway.ErrExitUnavailable
		}
		release()
		code := aiNetworkCode(err)
		if trace != nil {
			trace.Error = code
		}
		if errors.Is(err, gateway.ErrExitUnavailable) || req.Context().Err() != nil || (code == "AI_NETWORK_FAILED" && r == nil) {
			return nil, err
		}
		return nil, gateway.NetworkError(code)
	}
	res.Body = &aiExitBody{res.Body, release, trace}
	return res, nil
}

func (n *aiNetwork) observeMixed(r *aiExitRuntime, trace *model.AINetworkTrace, source netip.AddrPort, start time.Time) {
	m := singservice.PtrFromContext[trafficcontrol.Manager](r.core.ctx)
	if m == nil || !source.IsValid() {
		return
	}
	// Mixed connections are single-use. Require both the source socket and
	// creation time so an old connection on a recycled port cannot qualify.
	find := func(list []*trafficcontrol.TrackerMetadata) bool {
		for _, v := range list {
			if v == nil || v.CreatedAt.Before(start) || v.Metadata.Inbound != "mixed-in" ||
				v.Metadata.Network != N.NetworkTCP || v.Metadata.Source.Port != source.Port() ||
				v.Metadata.Source.Addr.Unmap() != source.Addr().Unmap() {
				continue
			}
			if v.OutboundType == C.TypeDirect {
				trace.Actual = "direct"
			} else if v.OutboundType != C.TypeBlock && v.OutboundType != C.TypeDNS && v.OutboundType != "" {
				trace.Actual = "node"
				trace.Node = n.pool.nodeName(r.generation(), n.db, v.Outbound)
			}
			for _, tag := range v.Chain {
				out, _ := r.manager.Outbound(tag)
				if _, group := out.(adapter.OutboundGroup); group {
					trace.ActualGroup = tag
					break
				}
			}
			return true
		}
		return false
	}
	if !find(m.Connections()) {
		find(m.ClosedConnections())
	}
}
