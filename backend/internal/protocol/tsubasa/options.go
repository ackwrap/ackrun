package tsubasa

import (
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"time"

	transport "github.com/ackwrap/ackrun/internal/protocol/tsubasa/transport"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
)

const Type = "tsubasa"

// SplitLookNames follows the transport's comma and whitespace separators.
func SplitLookNames(value string) []string {
	return strings.Fields(strings.ReplaceAll(value, ",", " "))
}

type Options struct {
	option.DialerOptions
	option.ServerOptions
	Network           option.NetworkList `json:"network,omitempty"`
	UDP               *bool              `json:"udp,omitempty"`
	Password          string             `json:"password"`
	Ports             []uint16           `json:"ports,omitempty"`
	Servers           []string           `json:"servers,omitempty"`
	Also              []string           `json:"also,omitempty"`
	KeepAlive         string             `json:"keep_alive,omitempty"`
	Paths             int                `json:"paths,omitempty"`
	MTU               int                `json:"mtu,omitempty"`
	FEC               bool               `json:"fec,omitempty"`
	FECGen            int                `json:"fec_gen,omitempty"`
	FECMin            int                `json:"fec_min,omitempty"`
	FECMax            int                `json:"fec_max,omitempty"`
	FECFlush          string             `json:"fec_flush,omitempty"`
	FECAdapt          string             `json:"fec_adapt,omitempty"`
	FECTarget         float64            `json:"fec_target,omitempty"`
	HARQ              *bool              `json:"harq,omitempty"`
	CC                bool               `json:"cc,omitempty"`
	Window            string             `json:"window,omitempty"`
	Policy            string             `json:"policy,omitempty"`
	MaxRate           string             `json:"max_rate,omitempty"`
	ConnWindow        string             `json:"conn_window,omitempty"`
	StreamWindow      string             `json:"stream_window,omitempty"`
	StreamSendBuffer  string             `json:"stream_send_buffer,omitempty"`
	TailRepair        *bool              `json:"tail_repair,omitempty"`
	Reorder           *bool              `json:"reorder,omitempty"`
	ReorderHold       string             `json:"reorder_hold,omitempty"`
	ReorderDepth      int                `json:"reorder_depth,omitempty"`
	Calibrate         *bool              `json:"calibrate,omitempty"`
	CalibrateSizes    []int              `json:"calibrate_sizes,omitempty"`
	CalibrateMin      int                `json:"calibrate_min,omitempty"`
	CalibrateMax      int                `json:"calibrate_max,omitempty"`
	CalibrateRepeat   int                `json:"calibrate_repeat,omitempty"`
	CalibrateTimeout  string             `json:"calibrate_timeout,omitempty"`
	CalibrateInterval string             `json:"calibrate_interval,omitempty"`
	PMTU              *bool              `json:"pmtu,omitempty"`
	Obfs              bool               `json:"obfs,omitempty"`
	ObfsPrefix        string             `json:"obfs_prefix,omitempty"`
	Autotune          string             `json:"autotune,omitempty"`
	Look              string             `json:"look,omitempty"`
	LookName          string             `json:"look_name,omitempty"`
	Hello             string             `json:"hello,omitempty"`
	Rests             bool               `json:"rests,omitempty"`
	RenewFlows        *bool              `json:"renew_flows,omitempty"`
	Hop               string             `json:"hop,omitempty"`
}

func (o Options) servers() ([]M.Socksaddr, error) {
	servers := []M.Socksaddr{o.ServerOptions.Build()}
	for _, raw := range o.Servers {
		host, port, err := net.SplitHostPort(raw)
		n, portErr := strconv.ParseUint(port, 10, 16)
		if err != nil || portErr != nil || n == 0 {
			return nil, errors.New("tsubasa: invalid fallback server")
		}
		servers = append(servers, M.ParseSocksaddrHostPort(host, uint16(n)))
	}
	for i, server := range servers {
		if len(o.Ports) != 0 {
			// Resolve the primary and each fallback on an allowed port from
			// the very first dial. Explicit forwarding addresses keep theirs.
			server.Port = o.Ports[0]
			servers[i] = server
		}
		if !server.IsValid() || server.Port == 0 || strings.ContainsAny(server.Fqdn, " /:@?#[]\\\t\r\n") {
			return nil, errors.New("tsubasa: invalid server or port")
		}
	}
	return servers, nil
}

// AlternateHosts supplies only the user-configured fallback and path addresses
// to the existing node bypass logic. Never promote peers learned on the wire.
func (o Options) AlternateHosts() []string {
	servers, err := o.servers()
	if err != nil {
		return nil
	}
	var hosts []string
	for _, server := range servers[1:] {
		hosts = append(hosts, server.AddrString())
	}
	for _, raw := range o.Also {
		if ap, err := additionalAddress(raw); err == nil {
			hosts = append(hosts, ap.Addr().String())
		}
	}
	return hosts
}

func additionalAddress(raw string) (netip.AddrPort, error) {
	if ip, err := netip.ParseAddr(raw); err == nil {
		return netip.AddrPortFrom(ip.Unmap(), 0), nil
	}
	ap, err := netip.ParseAddrPort(raw)
	if err != nil || ap.Port() == 0 {
		return netip.AddrPort{}, errors.New("tsubasa: invalid additional endpoint")
	}
	return netip.AddrPortFrom(ap.Addr().Unmap(), ap.Port()), nil
}

func (o Options) config() (transport.Config, error) {
	var cfg transport.Config
	if o.Hello != "" && (o.Look != "quic" || o.Hello != "browser") {
		return cfg, errors.New("tsubasa: browser hello requires the QUIC look")
	}
	if o.UDP != nil && !*o.UDP && o.Network != "" && o.Network != "tcp" {
		return cfg, errors.New("tsubasa: conflicting UDP and network options")
	}
	cfg = transport.Config{
		Password: o.Password, Paths: o.Paths, MTU: o.MTU, Window: o.Window, Policy: o.Policy,
		FEC: o.FEC, FECGen: o.FECGen, FECMin: o.FECMin, FECMax: o.FECMax, FECTarget: o.FECTarget,
		DisableHARQ: o.HARQ != nil && !*o.HARQ, CC: o.CC, ReorderDepth: o.ReorderDepth,
		Obfs: o.Obfs, ObfsPrefix: o.ObfsPrefix, Look: o.Look, LookName: o.LookName,
		TwoKeys: o.Hello == "browser", Rests: o.Rests,
		Ports:              o.Ports,
		DisableRenewFlows:  o.RenewFlows != nil && !*o.RenewFlows,
		DisableCalibration: o.Calibrate != nil && !*o.Calibrate,
		DisablePMTU:        o.PMTU != nil && !*o.PMTU,
		Calibration:        transport.Calibration{Sizes: o.CalibrateSizes, MinWire: o.CalibrateMin, MaxWire: o.CalibrateMax, Repeat: o.CalibrateRepeat},
	}
	for _, raw := range o.Also {
		ap, err := additionalAddress(raw)
		if err != nil {
			return cfg, err
		}
		cfg.Also = append(cfg.Also, ap)
	}
	var err error
	if cfg.KeepAlive, err = transport.ParseInterval(o.KeepAlive); err != nil {
		return cfg, errors.New("tsubasa: invalid keep_alive")
	}
	if cfg.Hop, err = transport.ParseInterval(o.Hop); err != nil {
		return cfg, errors.New("tsubasa: invalid hop")
	}
	if o.Autotune != "" {
		if cfg.Autotune, err = time.ParseDuration(o.Autotune); err != nil {
			return cfg, errors.New("tsubasa: invalid autotune")
		}
	}
	if o.CalibrateTimeout != "" {
		if cfg.Calibration.RoundTimeout, err = time.ParseDuration(o.CalibrateTimeout); err != nil {
			return cfg, errors.New("tsubasa: invalid calibrate_timeout")
		}
	}
	if o.CalibrateInterval != "" {
		if cfg.Calibration.Interval, err = time.ParseDuration(o.CalibrateInterval); err != nil {
			return cfg, errors.New("tsubasa: invalid calibrate_interval")
		}
	}
	options := transport.Options{
		MaxRate: o.MaxRate, ConnWindow: o.ConnWindow, StreamWindow: o.StreamWindow,
		StreamSendBuffer: o.StreamSendBuffer, TailRepair: o.TailRepair, Reorder: o.Reorder,
		ReorderHold: o.ReorderHold, FECFlush: o.FECFlush, FECAdapt: o.FECAdapt,
	}
	if err := options.Apply(&cfg); err != nil {
		return cfg, err
	}
	return cfg, nil
}

// Validate does not resolve names, derive keys or open sockets during import.
func (o Options) Validate() error {
	if _, err := o.servers(); err != nil {
		return err
	}
	cfg, err := o.config()
	if err != nil {
		return err
	}
	return cfg.Validate()
}
