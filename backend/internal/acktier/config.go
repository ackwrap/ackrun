package acktier

import (
	"errors"
	"net/netip"
	"net/url"
	"strings"
)

var (
	ErrUnsupported  = errors.New("AckTier 组网目前支持 Windows 和 macOS")
	ErrShareTUN     = errors.New("AckTier 需要一个可共享的 system TUN 入站")
	ErrBeforeDevice = errors.New("未打开 sing-box TUN")
)

const standaloneName = "acktier"

type Status struct {
	Status        string `json:"status"`
	Mode          string `json:"mode,omitempty"`
	InterfaceName string `json:"interface_name,omitempty"`
	Error         string `json:"error,omitempty"`
}

type Config struct {
	ServerURL         string `json:"server_url"`
	AuthKey           string `json:"auth_key,omitempty"`
	Hostname          string `json:"hostname,omitempty"`
	UDPListen         string `json:"udp_listen,omitempty"`
	OwnerTrustFile    string `json:"owner_trust_file,omitempty"`
	AllowInsecureHTTP bool   `json:"allow_insecure_http,omitempty"`
}

func (cfg *Config) Validate() error {
	cfg.ServerURL = strings.TrimRight(strings.TrimSpace(cfg.ServerURL), "/")
	u, err := url.Parse(cfg.ServerURL)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" {
		return errors.New("AckTier server_url 必须是控制服务 URL")
	}
	hostIP, _ := netip.ParseAddr(u.Hostname())
	loopback := hostIP.IsLoopback() || strings.EqualFold(u.Hostname(), "localhost")
	if u.Scheme != "https" && (u.Scheme != "http" || !(loopback || cfg.AllowInsecureHTTP)) {
		return errors.New("AckTier 控制服务需要 HTTPS，本机回环或显式启用 allow_insecure_http 时可用 HTTP")
	}
	if cfg.UDPListen == "" {
		cfg.UDPListen = "0.0.0.0:0"
	}
	if _, err := netip.ParseAddrPort(cfg.UDPListen); err != nil {
		return errors.New("AckTier udp_listen 必须是 IP 地址和端口")
	}
	return nil
}
