package tsubasa

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"slices"
	"sync"
	"time"

	transport "github.com/ackwrap/ackrun/internal/protocol/tsubasa/transport"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/common/dialer"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing/common/bufio"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

func RegisterOutbound(registry *outbound.Registry) {
	outbound.Register[Options](registry, Type, NewOutbound)
}

type Outbound struct {
	outbound.Adapter
	newClient func() *transport.Client
	timeout   time.Duration
	mu        sync.Mutex
	client    *transport.Client
	users     int
	closeIdle bool
	warm      *time.Timer
	draining  sync.WaitGroup
	closed    bool
}

var (
	_ adapter.Lifecycle               = (*Outbound)(nil)
	_ adapter.InterfaceUpdateListener = (*Outbound)(nil)
	_ adapter.OutboundWithMultiplex   = (*Outbound)(nil)
	_ adapter.IdleConnectionKeeper    = (*Outbound)(nil)
)

func NewOutbound(ctx context.Context, _ adapter.Router, _ log.ContextLogger, tag string, options Options) (adapter.Outbound, error) {
	cfg, err := options.config()
	if err != nil {
		return nil, err
	}
	addresses, err := options.servers()
	if err != nil {
		return nil, err
	}
	d, err := dialer.NewWithOptions(dialer.Options{
		Context: ctx, Options: options.DialerOptions, ResolverOnDetour: true,
		RemoteIsDomain: slices.ContainsFunc(addresses, M.Socksaddr.IsDomain),
	})
	if err != nil {
		return nil, err
	}

	// Every path, including replacements, must inherit sing-box's socket
	// protection, interface selection, routing mark and any configured detour.
	cfg.DialPath = func(ctx context.Context, ap netip.AddrPort) (net.PacketConn, net.Addr, error) {
		pc, err := d.ListenPacket(ctx, M.SocksaddrFromNetIP(ap))
		return pc, net.UDPAddrFromAddrPort(ap), err
	}
	network := options.Network.Build()
	if options.UDP != nil && !*options.UDP {
		network = []string{N.NetworkTCP}
	}
	servers := make([]transport.ServerDialer, 0, len(addresses))
	for _, server := range addresses {
		servers = append(servers, transport.ServerDialer{
			Port: server.Port,
			Dial: func(ctx context.Context) (net.PacketConn, net.Addr, error) {
				if !server.IsDomain() {
					return cfg.DialPath(ctx, server.AddrPort())
				}
				// The path manager needs the actual peer IP, not a NAT-wrapped domain.
				resolver, ok := d.(dialer.PacketDialerWithDestination)
				if !ok {
					return nil, nil, errors.New("tsubasa: server resolver unavailable")
				}
				pc, addr, err := resolver.ListenPacketWithDestination(ctx, server)
				if err != nil {
					return nil, nil, err
				}
				if pc == nil || !addr.IsValid() {
					if pc != nil {
						_ = pc.Close()
					}
					return nil, nil, errors.New("tsubasa: missing resolved server address")
				}
				return pc, net.UDPAddrFromAddrPort(netip.AddrPortFrom(addr, server.Port)), nil
			},
		})
	}
	create, err := transport.NewClientFactory(cfg, servers)
	if err != nil {
		return nil, err
	}
	timeout := time.Duration(options.ConnectTimeout)
	if timeout <= 0 {
		timeout = C.TCPTimeout
	}
	return &Outbound{
		Adapter:   outbound.NewAdapterWithDialerOptions(Type, tag, network, options.DialerOptions),
		newClient: create, timeout: timeout,
	}, nil
}

func (o *Outbound) Start(stage adapter.StartStage, scope *adapter.Scope) error {
	if stage == adapter.StartStateInitialize {
		scope.Add(func() error {
			o.mu.Lock()
			o.closed = true
			o.retireLocked()
			o.mu.Unlock()
			o.draining.Wait()
			return nil
		})
	}
	return nil
}

func (o *Outbound) MultiplexEnabled() bool { return true }

// Detach the entire generation, including pending dials. Network reset
// must not wait for the old session's farewell packets and socket writers.
func (o *Outbound) retireLocked() {
	if o.client == nil {
		return
	}
	if o.warm != nil {
		o.warm.Stop()
		o.warm = nil
	}
	client := o.client
	o.client = nil
	o.users = 0
	o.draining.Add(1)
	go func() {
		defer o.draining.Done()
		_ = client.Close()
	}()
}

func (o *Outbound) InterfaceUpdated(context.Context) {
	o.mu.Lock()
	o.retireLocked()
	o.mu.Unlock()
}

func (o *Outbound) SetKeepIdleConnections(keep bool) {
	o.mu.Lock()
	o.closeIdle = !keep
	if !keep && o.users == 0 {
		o.retireLocked()
	}
	o.mu.Unlock()
}

func (o *Outbound) CloseIdleConnections() {
	o.mu.Lock()
	if o.users == 0 {
		o.retireLocked()
	}
	o.mu.Unlock()
}

func (o *Outbound) acquire(ctx context.Context, network string) (*transport.Client, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if !slices.Contains(o.Network(), network) {
		return nil, net.UnknownNetworkError(network)
	}
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.closed {
		return nil, net.ErrClosed
	}
	if o.client == nil {
		o.client = o.newClient()
	}
	// Count the dial itself and PacketConns that have not written yet.
	o.users++
	return o.client, nil
}

func (o *Outbound) release(client *transport.Client, warm bool) {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.client != client {
		return
	}
	o.users--
	if !o.closeIdle || o.users != 0 {
		return
	}
	if warm {
		// URLTest opens a warm-up stream followed by the measured one.
		// Bound retention if the probe is cancelled between the two.
		if o.warm == nil {
			o.warm = time.AfterFunc(C.TCPTimeout, func() {
				o.mu.Lock()
				defer o.mu.Unlock()
				if o.client == client {
					o.warm = nil
					if o.users == 0 && o.closeIdle {
						o.retireLocked()
					}
				}
			})
		}
		return
	}
	o.retireLocked()
}

// URLTest ignores cancellation and net.Error timeouts. Only expiration of
// our own handshake budget is a node failure. Preserve caller cancellation.
var errConnectTimeout = errors.New("tsubasa: session establishment timed out")

func (o *Outbound) dialError(ctx context.Context, client *transport.Client, err error) error {
	o.release(client, false)
	if context.Cause(ctx) == errConnectTimeout {
		return errConnectTimeout
	}
	return err
}

func (o *Outbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	network = N.NetworkName(network)
	if network == N.NetworkUDP {
		pc, err := o.ListenPacket(ctx, destination)
		if err != nil {
			return nil, err
		}
		return bufio.NewBindPacketConn(pc, destination), nil
	}
	ctx, cancel := context.WithTimeoutCause(ctx, o.timeout, errConnectTimeout)
	defer cancel()
	client, err := o.acquire(ctx, network)
	if err != nil {
		return nil, err
	}
	conn, err := client.DialContext(ctx, network, destination.String())
	if err != nil {
		return nil, o.dialError(ctx, client, err)
	}
	warm := adapter.KeepSessionFromContext(ctx)
	return &streamConn{conn, sync.OnceFunc(func() { o.release(client, warm) })}, nil
}

func (o *Outbound) ListenPacket(ctx context.Context, _ M.Socksaddr) (net.PacketConn, error) {
	ctx, cancel := context.WithTimeoutCause(ctx, o.timeout, errConnectTimeout)
	defer cancel()
	client, err := o.acquire(ctx, N.NetworkUDP)
	if err != nil {
		return nil, err
	}
	pc, err := client.ListenPacket(ctx)
	if err != nil {
		return nil, o.dialError(ctx, client, err)
	}
	return bufio.NewPacketConn(&packetConn{pc, sync.OnceFunc(func() { o.release(client, false) })}), nil
}

type streamConn struct {
	*transport.Conn
	release func()
}

func (c *streamConn) Close() error {
	err := c.Conn.Close()
	c.release()
	return err
}

type packetConn struct {
	*transport.PacketConn
	release func()
}

func (c *packetConn) Close() error {
	err := c.PacketConn.Close()
	c.release()
	return err
}
