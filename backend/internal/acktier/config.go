package acktier

import (
	"errors"
	"net/netip"
	"net/url"
	"strings"

	"github.com/ackwrap/acktier/pkg/client"
)

var ErrUnsupported = errors.New("AckTier mesh networking supports Linux (including OpenWrt), Windows, and macOS")
var ErrNotAuthorized = errors.New("Start AckTier and obtain network authorization first")
var ErrAwaitingAuthorization = errors.New("AckTier has no active owner authorization")

// InterfaceName identifies the dedicated Windows and Linux mesh adapter.
const InterfaceName = "acktier"
const defaultUDPListen = "0.0.0.0:0"

type Status struct {
	Status                string `json:"status"`
	Mode                  string `json:"mode,omitempty"`
	InterfaceName         string `json:"interface_name,omitempty"`
	IPv4                  string `json:"ipv4,omitempty"`
	IPv6                  string `json:"ipv6,omitempty"`
	AwaitingAuthorization bool   `json:"awaiting_authorization,omitempty"`
	Error                 string `json:"error,omitempty"`
}

type Config struct {
	ServerURL          string                     `json:"server_url"`
	AuthKey            string                     `json:"auth_key,omitempty"`
	Hostname           string                     `json:"hostname,omitempty"`
	UDPListen          string                     `json:"udp_listen,omitempty"`
	OwnerTrustFile     string                     `json:"owner_trust_file,omitempty"`
	EnrollmentTrust    string                     `json:"enrollment_trust,omitempty"`
	AllowInsecureHTTP  bool                       `json:"allow_insecure_http,omitempty"`
	TransportListeners *client.TransportListeners `json:"-"`
}

type Preferences struct {
	ServerURL          string                     `json:"server_url"`
	Hostname           string                     `json:"hostname"`
	UDPListen          string                     `json:"udp_listen"`
	TransportListeners *client.TransportListeners `json:"transport_listeners,omitempty"`
}

func (p Preferences) Listeners() client.TransportListeners {
	if p.TransportListeners != nil {
		return *p.TransportListeners
	}
	if p.UDPListen != "" {
		return client.TransportListeners{UDP: p.UDPListen}
	}
	return client.TransportListeners{UDP: defaultUDPListen}
}

func (p *Preferences) Validate() error {
	p.Hostname = strings.TrimSpace(p.Hostname)
	p.UDPListen = strings.TrimSpace(p.UDPListen)
	p.ServerURL = strings.TrimSpace(p.ServerURL)
	if len(p.Hostname) > 253 || strings.ContainsAny(p.Hostname, "\r\n\x00") {
		return errors.New("AckTier hostname is invalid")
	}
	if p.ServerURL == "" {
		if p.UDPListen != "" {
			if _, err := netip.ParseAddrPort(p.UDPListen); err != nil {
				return errors.New("AckTier udp_listen must be an IP address and port")
			}
		}
		return nil
	}
	cfg := Config{ServerURL: p.ServerURL, UDPListen: p.UDPListen}
	if err := cfg.Validate(); err != nil {
		return err
	}
	p.ServerURL, p.UDPListen = cfg.ServerURL, cfg.UDPListen
	return nil
}

type Overview struct {
	DaemonRunning bool                     `json:"daemonRunning"`
	Status        *client.StatusResponse   `json:"status,omitempty"`
	Mesh          *client.MeshStatusReport `json:"mesh,omitempty"`
}

type DNSResult struct {
	FQDN string `json:"fqdn"`
	IPv4 string `json:"ipv4,omitempty"`
	IPv6 string `json:"ipv6,omitempty"`
}

func (cfg *Config) Validate() error {
	if len(cfg.EnrollmentTrust) > 64*1024 {
		return errors.New("AckTier owner trust exceeds 64 KiB")
	}
	if cfg.EnrollmentTrust != "" && cfg.OwnerTrustFile != "" {
		return errors.New("Provide only one AckTier owner trust file")
	}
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
	if cfg.UDPListen != "" {
		if _, err := netip.ParseAddrPort(cfg.UDPListen); err != nil {
			return errors.New("AckTier udp_listen must be an IP address and port")
		}
	}
	return nil
}
