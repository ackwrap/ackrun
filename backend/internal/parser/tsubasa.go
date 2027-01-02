package parser

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/protocol/tsubasa"
	transport "github.com/ackwrap/ackrun/internal/protocol/tsubasa/transport"
)

// Only protocol settings can come from a share link. In particular a query
// must not set a detour, socket mark, local interface or resolver.
var tsubasaFields = map[string]string{
	"paths": "int", "mtu": "int", "fec": "bool", "fec_gen": "int", "fec_min": "int", "fec_max": "int",
	"fec_flush": "string", "fec_adapt": "string", "fec_target": "float", "harq": "bool", "cc": "bool",
	"keep_alive": "string", "also": "list", "servers": "list", "window": "string", "policy": "string",
	"max_rate": "string", "conn_window": "string", "stream_window": "string", "stream_send_buffer": "string",
	"tail_repair": "bool", "reorder": "bool", "reorder_hold": "string", "reorder_depth": "int",
	"calibrate": "bool", "calibrate_sizes": "sizes", "calibrate_min": "int", "calibrate_max": "int",
	"calibrate_repeat": "int", "calibrate_timeout": "string", "calibrate_interval": "string", "pmtu": "bool",
	"obfs": "bool", "obfs_prefix": "string", "autotune": "string", "look": "string", "look_name": "string",
	"hello": "string", "rests": "bool", "hop": "string", "renew_flows": "bool", "ports": "ports",
}

// Official links contain a list of individual ports. Mihomo configurations
// also allow ranges. Bound the expansion and preserve the priority order.
func tsubasaPorts(value any) ([]uint16, error) {
	items, ok := value.([]any)
	if !ok {
		items = []any{value}
	}
	var ports []uint16
	for _, item := range items {
		list := strings.ReplaceAll(fmt.Sprint(item), "/", ",")
		for part := range strings.SplitSeq(list, ",") {
			first, last, ranged := strings.Cut(part, "-")
			lo, err := strconv.ParseUint(strings.TrimSpace(first), 10, 16)
			if err != nil || lo == 0 {
				return nil, errors.New("invalid Tsubasa port")
			}
			hi := lo
			if ranged {
				hi, err = strconv.ParseUint(strings.TrimSpace(last), 10, 16)
			}
			if err != nil || hi < lo || hi-lo+1 > uint64(transport.MaxClientPorts-len(ports)) {
				return nil, errors.New("invalid Tsubasa port range")
			}
			for p := lo; p <= hi; p++ {
				ports = append(ports, uint16(p))
			}
		}
	}
	if len(ports) == 0 {
		return nil, errors.New("empty Tsubasa port list")
	}
	// The transport checks duplicates when validating the complete config.
	return ports, nil
}

func validTsubasaTunnelIP(value string) bool {
	first, second, dual := strings.Cut(value, ",")
	a, err := netip.ParsePrefix(strings.TrimSpace(first))
	if err != nil || !dual {
		return err == nil
	}
	b, err := netip.ParsePrefix(strings.TrimSpace(second))
	return err == nil && a.Addr().Is4() && b.Addr().Is6()
}

func tsubasaKey(key string) string {
	switch key {
	case "sni":
		return "look_name"
	case "keepalive":
		return "keep_alive"
	}
	return strings.ReplaceAll(key, "-", "_")
}

func parseTsubasaValue(kind, v string) (any, error) {
	switch kind {
	case "int":
		return strconv.Atoi(v)
	case "float":
		return strconv.ParseFloat(v, 64)
	case "bool":
		return strconv.ParseBool(v)
	case "list":
		return strings.Split(v, ","), nil
	case "sizes":
		var sizes []int
		for _, raw := range strings.Split(v, ",") {
			size, err := strconv.Atoi(raw)
			if err != nil {
				return nil, err
			}
			sizes = append(sizes, size)
		}
		return sizes, nil
	}
	return nil, errors.New("unknown Tsubasa option")
}

func parseTsubasa(raw string) (*model.ParsedNode, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || u.User == nil || u.Path != "" && u.Path != "/" {
		return nil, errors.New("invalid Tsubasa link")
	}
	port, err := strconv.ParseUint(u.Port(), 10, 16)
	if err != nil || port == 0 {
		return nil, errors.New("invalid Tsubasa port")
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return nil, errors.New("invalid Tsubasa query")
	}
	password := u.User.Username()
	if suffix, ok := u.User.Password(); ok {
		password += ":" + suffix
	}
	if password == "" {
		return nil, errors.New("missing Tsubasa password")
	}
	cfg := map[string]any{"type": "tsubasa", "server": u.Hostname(), "server_port": port, "password": password}
	node := &model.ParsedNode{Name: firstNonEmpty(u.Fragment, u.Host), Type: "tsubasa", Server: u.Hostname(), ServerPort: int(port), Raw: raw}
	for key, values := range query {
		key = tsubasaKey(key)
		if len(values) != 1 || cfg[key] != nil {
			return nil, errors.New("invalid or duplicate Tsubasa option")
		}
		v := values[0]
		switch key {
		case "via":
			node.UnsupportedReason = "Tsubasa relay chains are not supported"
			continue
		case "ports":
			if strings.ContainsAny(v, "-/") {
				return nil, errors.New("invalid Tsubasa port list")
			}
		case "ip":
			// This assigns an inner address in VPN mode. Streams never create
			// an IP interface. Preserve the original URI for re-sharing.
			if !validTsubasaTunnelIP(v) {
				return nil, errors.New("invalid Tsubasa tunnel address")
			}
			continue
		case "udp", "network", "transport":
		default:
			if _, known := tsubasaFields[key]; !known {
				node.UnsupportedReason = "Unsupported Tsubasa share link option"
				continue
			}
		}
		cfg[key] = v
	}
	if cfg["look"] == nil && query.Has("sni") {
		delete(cfg, "look_name")
	}
	if node.UnsupportedReason == "" {
		node.UnsupportedReason = normalizeTsubasaNode(cfg)
		node.ServerPort = getInt(cfg, "server_port")
	}
	data, err := json.Marshal(cfg)
	if err != nil {
		return nil, errors.New("invalid Tsubasa settings")
	}
	node.RawJSON = string(data)
	return node, nil
}

func normalizeClashTsubasa(cfg, proxy map[string]any) string {
	switch proxy["password"].(type) {
	case int, int64, uint64, float64:
		cfg["password"] = getString(proxy, "password")
	}
	for raw, value := range proxy {
		key := tsubasaKey(raw)
		switch key {
		case "udp":
			switch value.(type) {
			case int, float64:
				value = boolOrString(value)
			}
		case "network", "transport":
		case "server_ports":
			return "Tsubasa requires ports instead of server_ports"
		case "via":
			return "Tsubasa relay chains are not supported"
		default:
			if _, known := tsubasaFields[key]; !known {
				continue
			}
		}
		if _, exists := cfg[key]; exists {
			return "Duplicate Tsubasa option"
		}
		if tsubasaFields[key] == "string" {
			switch value.(type) {
			case int, int64, uint64, float64:
				value = getString(proxy, raw)
			}
		}
		cfg[key] = value
	}
	return normalizeTsubasaNode(cfg)
}

func normalizeTsubasaNode(cfg map[string]any) string {
	// URI, YAML and JSON share one conversion path. Expand aliases only
	// after collecting all fields so conflicts never depend on map order.
	for key, value := range cfg {
		kind, ok := tsubasaFields[key]
		if !ok {
			continue
		}
		if kind == "ports" {
			ports, err := tsubasaPorts(value)
			if err != nil {
				return "Invalid Tsubasa ports"
			}
			cfg[key] = ports
			continue
		}
		if list, ok := value.([]any); ok && (kind == "sizes" || kind == "list") {
			if len(list) == 0 {
				delete(cfg, key)
			} else if slices.Contains(list, nil) {
				return "Invalid Tsubasa " + key
			}
		} else if value == nil || value == "" {
			delete(cfg, key)
		}
	}
	for _, key := range []string{"transport", "look", "hello", "obfs", "obfs_prefix", "network"} {
		if text, ok := cfg[key].(string); ok {
			cfg[key] = strings.ToLower(text)
		}
	}
	switch cfg["transport"] {
	case nil, "", "udp":
	case "tcp":
		// Older official links used tcp/tls for what is now udp/quic.
		if cfg["look"] == "tls" {
			cfg["look"] = "quic"
		}
	default:
		return "Tsubasa Streams supports UDP transport only"
	}
	delete(cfg, "transport")
	switch cfg["obfs"] {
	case "tls":
		if _, exists := cfg["obfs_prefix"]; exists {
			return "Duplicate Tsubasa obfs prefix"
		}
		cfg["obfs"], cfg["obfs_prefix"] = true, "tls"
	case "none":
		delete(cfg, "obfs")
	}
	for key, value := range cfg {
		kind := tsubasaFields[key]
		if key == "udp" {
			kind = "bool"
		}
		if text, ok := value.(string); ok && kind != "" && kind != "string" {
			parsed, err := parseTsubasaValue(kind, text)
			if err != nil {
				return "Invalid Tsubasa " + key
			}
			cfg[key] = parsed
		}
	}
	var node struct {
		tsubasa.Options
		Name string `json:"name"`
		Type string `json:"type"`
		Tag  string `json:"tag"`
	}
	data, err := json.Marshal(cfg)
	if err != nil {
		return "Invalid Tsubasa settings"
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&node); err != nil {
		return "Invalid or unsupported Tsubasa option"
	}
	if err := node.Validate(); err != nil {
		return "Invalid Tsubasa server, credentials or transport settings"
	}
	// One representation for UID calculation, sharing and sing-box generation.
	if len(node.Ports) != 0 {
		cfg["server_port"] = int(node.Ports[0])
	}
	if node.LookName != "" {
		cfg["look_name"] = strings.Join(tsubasa.SplitLookNames(node.LookName), ",")
	}
	delete(cfg, "udp")
	delete(cfg, "network")
	if node.UDP != nil && !*node.UDP {
		cfg["network"] = "tcp"
	} else if networks := slices.Compact(node.Network.Build()); len(networks) == 1 {
		cfg["network"] = networks[0]
	}
	return ""
}

func encodeTsubasaURI(node model.Node, cfg map[string]any) (string, error) {
	server, port, err := shareServerAddress(node, cfg)
	if err != nil {
		return "", err
	}
	password, _ := cfg["password"].(string)
	if password == "" {
		return "", errors.New("missing Tsubasa password")
	}
	q := url.Values{}
	for key := range tsubasaFields {
		value, ok := cfg[key]
		if !ok || value == nil || value == "" {
			continue
		}
		if list, ok := value.([]any); ok {
			if len(list) == 0 {
				continue
			}
			items := make([]string, len(list))
			for i, item := range list {
				if number, ok := item.(float64); ok {
					items[i] = strconv.FormatFloat(number, 'f', -1, 64)
				} else if text, ok := item.(string); ok {
					items[i] = text
				} else {
					return "", fmt.Errorf("invalid Tsubasa %s", key)
				}
			}
			q.Set(key, strings.Join(items, ","))
		} else {
			text := getString(cfg, key)
			if key == "look_name" {
				key = "sni"
			}
			q.Set(key, text)
		}
	}
	if q.Get("obfs_prefix") == "tls" && q.Get("obfs") == "true" {
		q.Set("obfs", "tls")
		q.Del("obfs_prefix")
	}
	if cfg["network"] == "tcp" || cfg["udp"] == false {
		q.Set("udp", "false")
	} else if cfg["network"] == "udp" {
		q.Set("network", "udp")
	}
	return buildUserShareURI("tsubasa", password, "", server, port, q, node.Name), nil
}
