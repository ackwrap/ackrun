package acktier

import (
	"bytes"
	"crypto/ed25519"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/netip"
	"net/url"
	"strings"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/protocol"
	"github.com/ackwrap/acktier/pkg/types"
)

var ErrUnsupported = errors.New("AckTier mesh networking supports Linux (including OpenWrt), Windows, and macOS")
var ErrNotAuthorized = errors.New("Start AckTier and obtain network authorization first")
var ErrAwaitingAuthorization = errors.New("AckTier has no active owner authorization")

// InterfaceName identifies the dedicated Windows and Linux mesh adapter.
const InterfaceName = "acktier"
const defaultUDPListen = "0.0.0.0:0"
const maxOwnerTrustBytes = 64 * 1024

func ValidPeerTransport(peer string, proto types.TransportProto) bool {
	return peer != "" && len(peer) <= 253 && (proto == "auto" || proto == "direct" || proto.Valid())
}

var (
	ErrInvalidPeerTransport = errors.New("Invalid peer or transport protocol")
	ErrInvalidPeerRelay     = errors.New("Invalid peer relay path")
)

func ValidPeerRelay(peer, relay string, hops []types.PeerRelayHopSpec) bool {
	target, err := types.ParsePublicKey(peer)
	if err != nil || target.IsZero() {
		return false
	}
	if relay == "auto" {
		return len(hops) == 0
	}
	via, err := types.ParsePublicKey(relay)
	if err != nil || via.IsZero() || target == via || len(hops) > protocol.MaxSourceRouteHops {
		return false
	}
	if len(hops) == 0 {
		return true
	}
	firstHop, err := types.ParsePublicKey(strings.TrimSpace(hops[0].Peer))
	return err == nil && firstHop == via
}

type Status struct {
	Status                string     `json:"status"`
	Mode                  string     `json:"mode,omitempty"`
	InterfaceName         string     `json:"interface_name,omitempty"`
	IPv4                  string     `json:"ipv4,omitempty"`
	IPv6                  string     `json:"ipv6,omitempty"`
	AwaitingAuthorization bool       `json:"awaiting_authorization,omitempty"`
	P2P                   *P2PStatus `json:"decentralized,omitempty"`
	P2PSaved              bool       `json:"p2p_saved,omitempty"`
	Error                 string     `json:"error,omitempty"`
}

type Config struct {
	ServerURL          string                     `json:"server_url"`
	AuthKey            string                     `json:"auth_key,omitempty"`
	Hostname           string                     `json:"hostname,omitempty"`
	UDPListen          string                     `json:"udp_listen,omitempty"`
	TLSCAFile          string                     `json:"tls_ca_file,omitempty"`
	OwnerTrustFile     string                     `json:"owner_trust_file,omitempty"`
	EnrollmentTrust    string                     `json:"enrollment_trust,omitempty"`
	AllowInsecureHTTP  bool                       `json:"allow_insecure_http,omitempty"`
	EnableUPnP         *bool                      `json:"enable_upnp,omitempty"`
	EnableLANDiscovery *bool                      `json:"enable_lan_discovery,omitempty"`
	RelayMode          types.RelayMode            `json:"relay_mode,omitempty"`
	RelayMaxMbps       float64                    `json:"relay_max_mbps,omitempty"`
	TransportListeners *client.TransportListeners `json:"-"`
	P2P                *P2PStart                  `json:"-"`
}

type Preferences struct {
	ServerURL            string                     `json:"server_url"`
	Hostname             string                     `json:"hostname"`
	UDPListen            string                     `json:"udp_listen"`
	TLSCAFile            string                     `json:"tls_ca_file,omitempty"`
	AllowInsecureHTTP    bool                       `json:"allow_insecure_http,omitempty"`
	EnableUPnP           *bool                      `json:"enable_upnp,omitempty"`
	EnableLANDiscovery   *bool                      `json:"enable_lan_discovery,omitempty"`
	RelayMode            types.RelayMode            `json:"relay_mode,omitempty"`
	RelayMaxMbps         float64                    `json:"relay_max_mbps,omitempty"`
	OwnerTrustConfigured bool                       `json:"owner_trust_configured,omitempty"`
	TransportListeners   *client.TransportListeners `json:"transport_listeners,omitempty"`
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

func (p Preferences) UPnPEnabled() bool {
	return p.EnableUPnP == nil || *p.EnableUPnP
}

func (p Preferences) LANDiscoveryEnabled() bool {
	return p.EnableLANDiscovery == nil || *p.EnableLANDiscovery
}

func (p Preferences) EffectiveRelayMode() types.RelayMode {
	switch p.RelayMode {
	case types.RelayModeAuto, types.RelayModeOn, types.RelayModeOff:
		return p.RelayMode
	default:
		return types.RelayModeOff
	}
}

func (p *Preferences) Validate() error {
	p.Hostname = strings.TrimSpace(p.Hostname)
	p.UDPListen = strings.TrimSpace(p.UDPListen)
	p.ServerURL = strings.TrimSpace(p.ServerURL)
	p.TLSCAFile = strings.TrimSpace(p.TLSCAFile)
	p.RelayMode = types.RelayMode(strings.TrimSpace(string(p.RelayMode)))
	p.OwnerTrustConfigured = false
	if len(p.Hostname) > 253 || strings.ContainsAny(p.Hostname, "\r\n\x00") {
		return errors.New("AckTier hostname is invalid")
	}
	p.Hostname = types.NormalizeHostname(p.Hostname)
	if err := validateNetworkOptions(p.TLSCAFile, p.RelayMode, p.RelayMaxMbps); err != nil {
		return err
	}
	if p.ServerURL == "" {
		if p.UDPListen != "" {
			if _, err := netip.ParseAddrPort(p.UDPListen); err != nil {
				return errors.New("AckTier udp_listen must be an IP address and port")
			}
		}
		return nil
	}
	cfg := Config{
		ServerURL:         p.ServerURL,
		UDPListen:         p.UDPListen,
		TLSCAFile:         p.TLSCAFile,
		AllowInsecureHTTP: p.AllowInsecureHTTP,
		RelayMode:         p.RelayMode,
		RelayMaxMbps:      p.RelayMaxMbps,
	}
	if err := cfg.Validate(); err != nil {
		return err
	}
	p.ServerURL, p.UDPListen, p.TLSCAFile = cfg.ServerURL, cfg.UDPListen, cfg.TLSCAFile
	return nil
}

type Overview struct {
	DaemonRunning bool                     `json:"daemonRunning"`
	SelfHostname  string                   `json:"selfHostname,omitempty"`
	Status        *client.StatusResponse   `json:"status,omitempty"`
	Mesh          *client.MeshStatusReport `json:"mesh,omitempty"`
}

type DNSResult struct {
	FQDN string `json:"fqdn"`
	IPv4 string `json:"ipv4,omitempty"`
	IPv6 string `json:"ipv6,omitempty"`
}

func (cfg *Config) Validate() error {
	if len(cfg.EnrollmentTrust) > maxOwnerTrustBytes {
		return errors.New("AckTier owner trust exceeds 64 KiB")
	}
	if cfg.EnrollmentTrust != "" && cfg.OwnerTrustFile != "" {
		return errors.New("Provide only one AckTier owner trust file")
	}
	cfg.TLSCAFile = strings.TrimSpace(cfg.TLSCAFile)
	cfg.RelayMode = types.RelayMode(strings.TrimSpace(string(cfg.RelayMode)))
	if err := validateNetworkOptions(cfg.TLSCAFile, cfg.RelayMode, cfg.RelayMaxMbps); err != nil {
		return err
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

func validateNetworkOptions(tlsCAFile string, relayMode types.RelayMode, relayMaxMbps float64) error {
	if len(tlsCAFile) > 1024 || strings.ContainsAny(tlsCAFile, "\r\n\x00") {
		return errors.New("AckTier TLS CA path is invalid")
	}
	switch relayMode {
	case "", types.RelayModeOff, types.RelayModeAuto, types.RelayModeOn:
	default:
		return errors.New("AckTier relay mode must be off, auto, or on")
	}
	if math.IsNaN(relayMaxMbps) || math.IsInf(relayMaxMbps, 0) || relayMaxMbps < 0 || relayMaxMbps > 100000 {
		return errors.New("AckTier relay bandwidth limit must be between 0 and 100000 Mbps")
	}
	return nil
}

func ValidateOwnerTrustJSON(raw []byte) error {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || len(trimmed) > maxOwnerTrustBytes {
		return errors.New("AckTier owner trust must be a non-empty JSON document up to 64 KiB")
	}
	var doc struct {
		PublicKey      string        `json:"publicKey"`
		MinimumVersion uint64        `json:"minimumVersion"`
		Overlay        types.Overlay `json:"overlay,omitzero"`
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&doc); err != nil {
		return errors.New("AckTier owner trust must be a valid trust JSON object")
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return errors.New("AckTier owner trust must contain a single JSON object")
	}
	rawKey, err := hex.DecodeString(doc.PublicKey)
	if err != nil || len(rawKey) != ed25519.PublicKeySize || doc.PublicKey != hex.EncodeToString(rawKey) ||
		bytes.Equal(rawKey, make([]byte, ed25519.PublicKeySize)) || doc.MinimumVersion == 0 {
		return errors.New("AckTier owner trust requires a valid lowercase Ed25519 publicKey and positive minimumVersion")
	}
	if err := doc.Overlay.Validate(); err != nil {
		return err
	}
	return nil
}
