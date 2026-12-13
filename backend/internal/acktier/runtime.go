//go:build (linux && !android) || windows || (darwin && !ios)

package acktier

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/logging"
)

const meshMTU = 1280

func deviceHostname(name string) string {
	if name = types.NormalizeHostname(name); name != "" {
		return name
	}
	name, _ = os.Hostname()
	if name = types.NormalizeHostname(name); name != "" {
		return name
	}
	return "acktier-node"
}

func launchSession(ctx context.Context, cfg Config, statePath string, baseDialer net.Dialer) (*meshSession, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if statePath == "" {
		return nil, errors.New("Missing AckTier Node Status Path")
	}
	tlsConfig := &tls.Config{MinVersion: tls.VersionTLS12}
	if cfg.TLSCAFile != "" {
		pemData, err := os.ReadFile(cfg.TLSCAFile)
		if err != nil {
			return nil, errors.New("Could not read AckTier TLS CA file")
		}
		pool, err := x509.SystemCertPool()
		if err != nil || pool == nil {
			pool = x509.NewCertPool()
		}
		if !pool.AppendCertsFromPEM(pemData) {
			return nil, errors.New("AckTier TLS CA file does not contain valid PEM certificates")
		}
		tlsConfig.RootCAs = pool
	}
	dialer, closeUnderlay, err := prepareUnderlay(baseDialer)
	if err != nil {
		return nil, err
	}
	listener := net.ListenConfig{Control: dialer.Control}
	transport := &http.Transport{
		DialContext:           dialer.DialContext,
		ForceAttemptHTTP2:     true,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 15 * time.Second,
		IdleConnTimeout:       90 * time.Second,
		TLSClientConfig:       tlsConfig,
	}
	closeSetup := func() error {
		transport.CloseIdleConnections()
		return closeUnderlay()
	}
	var node *client.Node
	device, err := openStandalonePacketDevice(func() client.StatusResponse { return node.Status() })
	if err != nil {
		return nil, errors.Join(err, closeSetup())
	}
	nodeConfig := client.DefaultNodeConfig(statePath)
	nodeConfig.TUNMode = client.TUNSystem
	nodeConfig.InterfaceName = InterfaceName
	nodeConfig.MTU = meshMTU
	nodeConfig.OwnerTrustFile = cfg.OwnerTrustFile
	nodeConfig.TLSCAFile = cfg.TLSCAFile
	nodeConfig.AllowInsecureHTTP = cfg.AllowInsecureHTTP
	nodeConfig.EnableUPnP = cfg.EnableUPnP == nil || *cfg.EnableUPnP
	nodeConfig.EnableLANDiscovery = cfg.EnableLANDiscovery == nil || *cfg.EnableLANDiscovery
	nodeConfig.Listen = func(network, address string) (net.Listener, error) {
		bindCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		return listener.Listen(bindCtx, network, address)
	}
	nodeConfig.ListenPacket = func(network, address string) (net.PacketConn, error) {
		bindCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		return listener.ListenPacket(bindCtx, network, address)
	}
	nodeConfig.DialContext = dialer.DialContext
	nodeConfig.HTTPClient = &http.Client{Transport: transport}
	listeners := (Preferences{TransportListeners: cfg.TransportListeners, UDPListen: cfg.UDPListen}).Listeners()
	nodeConfig.SetTransportListeners(listeners)
	if device != nil {
		nodeConfig.TUNMode = client.TUNCustom
		nodeConfig.CustomTUN = device
	}
	// Keep the SDK's TLS enforcement for loopback-only HTTP control.
	if strings.HasPrefix(cfg.ServerURL, "https://") || cfg.AllowInsecureHTTP {
		nodeConfig.RelayDial = dialer.DialContext
	}
	node, err = client.NewNode(nodeConfig)
	if err != nil {
		cleanupErr := closeSetup()
		if device != nil {
			cleanupErr = errors.Join(cleanupErr, device.Close())
		}
		if deviceErr := standaloneDeviceError(err); deviceErr != nil {
			return nil, errors.Join(deviceErr, cleanupErr)
		}
		return nil, errors.Join(errors.New("Could not initialize AckTier node state or owner trust"), cleanupErr)
	}
	closeNode := func() error {
		closeErr := node.Close()
		transport.CloseIdleConnections()
		return errors.Join(closeErr, closeUnderlay())
	}
	joinCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	hostname := deviceHostname(cfg.Hostname)
	if cfg.P2P != nil {
		if err := cfg.P2P.start(joinCtx, node, hostname); err != nil {
			return nil, errors.Join(err, closeNode())
		}
		session := &meshSession{node: node, close: closeNode, hostname: hostname, p2p: true}
		status := node.Status()
		if status.Decentralized != nil && status.Decentralized.PendingApproval {
			// The SDK configures the TUN only after it receives a signed map.
			session.watchApproval()
		} else if err := configureP2PCard(status); err != nil {
			return nil, errors.Join(err, closeNode())
		}
		return session, nil
	}
	relayMode := cfg.RelayMode
	if relayMode == "" {
		relayMode = types.RelayModeOff
	}
	maxRelayMbps := cfg.RelayMaxMbps
	if maxRelayMbps == 0 {
		// The SDK treats zero as "keep the saved cap" and a negative cap as
		// unlimited. Send the latter to explicitly clear a previous limit.
		maxRelayMbps = -1
	}
	// Keep the host's default routing under Ackwrap. This clears local exit
	// selection and route advertisements without changing signed route grants.
	nm, err := node.Up(joinCtx, client.UpOptions{
		ServerURL:         cfg.ServerURL,
		AuthKey:           cfg.AuthKey,
		EnrollmentTrust:   cfg.EnrollmentTrust,
		Hostname:          hostname,
		AllowInsecureHTTP: cfg.AllowInsecureHTTP,
		AdvertisedRoutes:  []netip.Prefix{},
		ExitNode:          "none",
		RelayMode:         relayMode,
		MaxRelayMbps:      maxRelayMbps,
	})
	if err != nil {
		contextErr := joinCtx.Err()
		cleanupErr := closeNode()
		// SDK errors can quote the URL or response body, including credentials.
		if contextErr != nil {
			return nil, errors.Join(contextErr, cleanupErr)
		}
		if errors.Is(err, client.ErrAwaitingOwner) && cleanupErr == nil {
			return nil, ErrAwaitingAuthorization
		}
		return nil, errors.Join(errors.New("Could not join AckTier. Verify the control service, enrollment code, and owner approval"), cleanupErr)
	}
	if err := joinCtx.Err(); err != nil {
		return nil, errors.Join(err, closeNode())
	}
	status := node.Status()
	if status.NetworkError != "" {
		return nil, errors.Join(errors.New("AckTier could not configure the mesh interface or routes"), closeNode())
	}
	if err := configureStandaloneCard(status.TUNName, nm.Self); err != nil {
		return nil, errors.Join(err, closeNode())
	}
	return &meshSession{node: node, close: closeNode, hostname: hostname}, nil
}

func configureP2PCard(status client.StatusResponse) error {
	if !status.NetworkAuthorized || status.NetworkError != "" {
		return errors.New("AckTier P2P could not configure the mesh interface")
	}
	ipv4, _ := netip.ParseAddr(status.IPv4)
	ipv6, _ := netip.ParseAddr(status.IPv6)
	return configureStandaloneCard(status.TUNName, types.PeerNode{IPv4: ipv4, IPv6: ipv6})
}

// SDK subscriptions report Join, not the later approval. Complete the same
// platform checks as a synchronous start even when no UI is polling us.
func (s *meshSession) watchApproval() {
	stop, done := make(chan struct{}), make(chan struct{})
	closeNode := s.close
	s.close = func() error {
		close(stop)
		<-done
		return closeNode()
	}
	s.checkingCard.Store(true)
	go func() {
		defer close(done)
		defer s.checkingCard.Store(false)
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
				status := s.node.Status()
				if !status.NetworkAuthorized && status.NetworkError == "" {
					continue
				}
				if err := configureP2PCard(status); err != nil {
					s.cardFailed.Store(true)
					logging.Error("core.acktier", "Could not configure the P2P interface after approval")
				} else {
					logging.Info("core.acktier", "AckTier P2P membership approved and interface ready")
				}
				return
			}
		}
	}()
}
