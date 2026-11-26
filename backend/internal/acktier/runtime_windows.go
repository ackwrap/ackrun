package acktier

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"syscall"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

func launchSession(ctx context.Context, cfg Config, statePath string, shared *sharedTUN) (*meshSession, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if statePath == "" {
		return nil, errors.New("缺少 AckTier 节点状态路径")
	}
	session := &meshSession{mode: "standalone", name: standaloneName}
	nodeConfig := client.NodeConfig{
		StatePath:         statePath,
		TUNMode:           client.TUNSystem,
		InterfaceName:     standaloneName,
		MTU:               meshMTU,
		OwnerTrustFile:    cfg.OwnerTrustFile,
		AllowInsecureHTTP: cfg.AllowInsecureHTTP,
	}
	var mesh *meshDevice
	var dialer net.Dialer
	if shared != nil {
		session.mode, session.name = "shared", shared.options.Name
		mesh = newMeshDevice(session.name, min(meshMTU, int(shared.options.MTU)))
		nodeConfig.TUNMode = client.TUNCustom
		nodeConfig.CustomTUN = mesh
		nodeConfig.MTU = mesh.MTU()
		if shared.options.AutoRoute {
			dialer = underlayDialer(shared.options)
		}
	}
	listener := net.ListenConfig{Control: dialer.Control}
	conn, err := listener.ListenPacket(ctx, "udp", cfg.UDPListen)
	if err != nil {
		return nil, errors.New("无法打开 AckTier 的 UDP 传输套接字")
	}
	nodeConfig.CustomUDPConn = conn
	var transport *http.Transport
	if dialer.Control != nil {
		transport = &http.Transport{
			DialContext:           dialer.DialContext,
			ForceAttemptHTTP2:     true,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 15 * time.Second,
			IdleConnTimeout:       90 * time.Second,
			TLSClientConfig:       &tls.Config{MinVersion: tls.VersionTLS12},
		}
		nodeConfig.HTTPClient = &http.Client{Transport: transport}
		// Keep the SDK's TLS enforcement for loopback-only HTTP control.
		if strings.HasPrefix(cfg.ServerURL, "https://") || cfg.AllowInsecureHTTP {
			nodeConfig.RelayDial = dialer.DialContext
		}
	}
	node, err := client.NewNode(nodeConfig)
	if err != nil {
		_ = conn.Close()
		var dllErr *syscall.DLLError
		if shared == nil && errors.As(err, &dllErr) {
			return nil, errors.New("AckTier 无法加载 wintun.dll，请检查 Ackwrap 可执行文件目录")
		}
		if shared == nil && strings.Contains(err.Error(), "Wintun") {
			return nil, errors.New("AckTier 无法创建 Wintun 网卡，请检查 Ackwrap 的管理员权限")
		}
		return nil, errors.New("无法初始化 AckTier 节点状态或所有者信任")
	}
	closeNode := func() error {
		if transport != nil {
			defer transport.CloseIdleConnections()
		}
		return node.Close()
	}
	joinCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	nm, err := node.Up(joinCtx, client.UpOptions{
		ServerURL:        cfg.ServerURL,
		AuthKey:          cfg.AuthKey,
		Hostname:         cfg.Hostname,
		AdvertisedRoutes: []netip.Prefix{},
		ExitNode:         "none",
		RelayMode:        types.RelayModeOff,
	})
	if err != nil {
		_ = closeNode()
		if joinCtx.Err() != nil {
			return nil, joinCtx.Err()
		}
		// SDK errors can quote the URL or response body, including credentials.
		return nil, errors.New("AckTier 控制服务连接或组网授权失败")
	}
	if err := joinCtx.Err(); err != nil {
		return nil, errors.Join(err, closeNode())
	}
	if shared == nil {
		if err := configureStandaloneCard(nm.Self); err != nil {
			return nil, errors.Join(err, closeNode())
		}
		session.close = closeNode
		return session, nil
	}
	addresses := mesh.addresses.Load()
	if addresses == nil {
		return nil, errors.Join(errors.New("AckTier 控制服务没有分配有效组网地址"), closeNode())
	}
	removeAliases, err := shared.addAliases(*addresses)
	if err != nil {
		return nil, errors.Join(err, closeNode())
	}
	if err := mesh.connect(shared.WinTun); err != nil {
		return nil, errors.Join(err, closeNode(), removeAliases())
	}
	shared.mesh.Store(mesh)
	session.close = func() error {
		err := errors.Join(closeNode(), removeAliases())
		shared.mesh.Store(nil)
		return err
	}
	return session, nil
}

func underlayDialer(options tun.Options) net.Dialer {
	defaultInterface := func() *control.Interface {
		if options.InterfaceMonitor == nil {
			return nil
		}
		iface := options.InterfaceMonitor.DefaultInterface()
		if iface == nil || iface.Name == options.Name {
			return nil
		}
		return iface
	}
	dialer := net.Dialer{Timeout: 10 * time.Second}
	dialer.Control = func(network, address string, conn syscall.RawConn) error {
		endpoint, _ := netip.ParseAddrPort(address)
		if endpoint.Addr().IsLoopback() {
			return nil
		}
		iface := defaultInterface()
		if iface == nil {
			return tun.ErrNoRoute
		}
		return control.BindToInterface(nil, iface.Name, iface.Index)(network, address, conn)
	}
	// Resolve through the physical adapter as well, since the system
	// resolver can otherwise return a sing-box FakeIP address.
	dnsDialer := &net.Dialer{Timeout: 3 * time.Second, Control: dialer.Control}
	dialer.Resolver = &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		iface := defaultInterface()
		if iface == nil {
			return nil, tun.ErrNoRoute
		}
		luid, err := winipcfg.LUIDFromIndex(uint32(iface.Index))
		if err != nil {
			return nil, err
		}
		servers, err := luid.DNS()
		if err != nil {
			return nil, err
		}
		for _, ip := range servers {
			conn, err := dnsDialer.DialContext(ctx, network, netip.AddrPortFrom(ip, 53).String())
			if err == nil {
				return conn, nil
			}
		}
		return nil, tun.ErrNoRoute
	}}
	return dialer
}
