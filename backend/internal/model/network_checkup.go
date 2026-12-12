package model

// NetworkCheckupEgress reports the observed egress IP and edge metadata for a
// single probe path (active core default outbound or the host's system route).
type NetworkCheckupEgress struct {
	Available bool   `json:"available"`
	IPv4      string `json:"ipv4,omitempty"`
	IPv6      string `json:"ipv6,omitempty"`
	IPv6Error string `json:"ipv6_error,omitempty"`
	Country   string `json:"country,omitempty"`
	Colo      string `json:"colo,omitempty"`
	Warp      string `json:"warp,omitempty"`
	Outbound  string `json:"outbound,omitempty"`
	Error     string `json:"error,omitempty"`
}

// NetworkCheckupDNSResolver is a DNS resolver observed by the DNS leak authority.
type NetworkCheckupDNSResolver struct {
	IP           string `json:"ip"`
	Country      string `json:"country,omitempty"`
	Organization string `json:"organization,omitempty"`
}

// NetworkCheckupTarget describes one staged reachability probe against a fixed
// external target, classifying failures by dns/connection/tls/response stage.
type NetworkCheckupTarget struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Host       string `json:"host"`
	State      string `json:"state"`
	Stage      string `json:"stage"`
	HTTPStatus int    `json:"http_status,omitempty"`
	DurationMs int64  `json:"duration_ms"`
	ObservedIP string `json:"observed_ip,omitempty"`
	Country    string `json:"country,omitempty"`
	Colo       string `json:"colo,omitempty"`
	Protocol   string `json:"protocol,omitempty"`
	Error      string `json:"error,omitempty"`
}

// NetworkCheckupResponse is the bounded, on-demand host/core diagnostic result
// paired with browser-side or client-side checks in the UI.
type NetworkCheckupResponse struct {
	CheckedAt    int64                       `json:"checked_at"`
	CoreRunning  bool                        `json:"core_running"`
	ProxyMode    string                      `json:"proxy_mode,omitempty"`
	InboundMode  string                      `json:"inbound_mode,omitempty"`
	ProbePath    string                      `json:"probe_path"`
	Egress       NetworkCheckupEgress        `json:"egress"`
	DirectEgress *NetworkCheckupEgress       `json:"direct_egress,omitempty"`
	Resolvers    []NetworkCheckupDNSResolver `json:"resolvers,omitempty"`
	DNSError     string                      `json:"dns_error,omitempty"`
	Targets      []NetworkCheckupTarget      `json:"targets"`
}
