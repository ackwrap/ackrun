//go:build linux || windows || darwin

package acktier

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

const meshMTU = 1280

func launchSession(ctx context.Context, cfg Config, statePath string, baseDialer net.Dialer) (*meshSession, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if statePath == "" {
		return nil, errors.New("Missing AckTier Node Status Path")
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
		TLSClientConfig:       &tls.Config{MinVersion: tls.VersionTLS12},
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
	nodeConfig := client.NodeConfig{
		StatePath:         statePath,
		TUNMode:           client.TUNSystem,
		InterfaceName:     InterfaceName,
		MTU:               meshMTU,
		OwnerTrustFile:    cfg.OwnerTrustFile,
		AllowInsecureHTTP: cfg.AllowInsecureHTTP,
		Listen: func(network, address string) (net.Listener, error) {
			bindCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			return listener.Listen(bindCtx, network, address)
		},
		ListenPacket: func(network, address string) (net.PacketConn, error) {
			bindCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			return listener.ListenPacket(bindCtx, network, address)
		},
		DialContext: dialer.DialContext,
		HTTPClient:  &http.Client{Transport: transport},
	}
	listeners := (Preferences{TransportListeners: cfg.TransportListeners}).Listeners()
	if cfg.UDPListen != "" {
		listeners.UDP = cfg.UDPListen
	}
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
	// Keep the host's default routing under Ackwrap. This clears local exit
	// selection and route advertisements without changing signed route grants.
	nm, err := node.Up(joinCtx, client.UpOptions{
		ServerURL:        cfg.ServerURL,
		AuthKey:          cfg.AuthKey,
		EnrollmentTrust:  cfg.EnrollmentTrust,
		Hostname:         cfg.Hostname,
		AdvertisedRoutes: []netip.Prefix{},
		ExitNode:         "none",
		RelayMode:        types.RelayModeOff,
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
	return &meshSession{node: node, close: closeNode}, nil
}
