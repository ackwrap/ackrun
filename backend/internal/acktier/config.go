package acktier

import (
	"errors"
	"net/netip"
	"net/url"
	"strings"
)

var ErrUnsupported = errors.New("AckTier mesh networking supports Linux (including OpenWrt), Windows, and macOS")

// InterfaceName identifies the dedicated Windows and Linux mesh adapter.
const InterfaceName = "acktier"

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
		return errors.New("AckTier server_url must be a control service URL")
	}
	hostIP, _ := netip.ParseAddr(u.Hostname())
	loopback := hostIP.IsLoopback() || strings.EqualFold(u.Hostname(), "localhost")
	if u.Scheme != "https" && (u.Scheme != "http" || !(loopback || cfg.AllowInsecureHTTP)) {
		return errors.New("The AckTier control service requires HTTPS. HTTP is allowed for loopback addresses or when allow_insecure_http is enabled")
	}
	if cfg.UDPListen == "" {
		cfg.UDPListen = "0.0.0.0:0"
	}
	if _, err := netip.ParseAddrPort(cfg.UDPListen); err != nil {
		return errors.New("AckTier udp_listen must be an IP address and port")
	}
	return nil
}
