package model

const (
	TrafficDimensionDomain   = "domain"
	TrafficDimensionSource   = "source"
	TrafficDimensionIP       = "ip"
	TrafficDimensionOutbound = "outbound"

	TrafficDirectionAll    = "all"
	TrafficDirectionProxy  = "proxy"
	TrafficDirectionDirect = "direct"
	TrafficDirectionBlock  = "block"
)

type TrafficInsightsQuery struct {
	Dimension string
	Direction string
	Search    string
	Limit     int
}

type TrafficInsightsExit struct {
	Outbound      string `json:"outbound"`
	Direction     string `json:"direction"`
	UploadBytes   int64  `json:"upload_bytes"`
	DownloadBytes int64  `json:"download_bytes"`
	Connections   int64  `json:"connections"`
}

type TrafficInsightsMatch struct {
	Rule      string   `json:"rule"`
	Outbound  string   `json:"outbound"`
	Direction string   `json:"direction"`
	Chain     []string `json:"chain,omitempty"`
	At        int64    `json:"at"`
}

type TrafficInsightsRow struct {
	Key               string                `json:"key"`
	Label             string                `json:"label"`
	Dimension         string                `json:"dimension"`
	UploadBytes       int64                 `json:"upload_bytes"`
	DownloadBytes     int64                 `json:"download_bytes"`
	Connections       int64                 `json:"connections"`
	ActiveConnections int64                 `json:"active_connections"`
	BlockedCount      int64                 `json:"blocked_count"`
	LastSeenAt        int64                 `json:"last_seen_at"`
	Exits             []TrafficInsightsExit `json:"exits"`
	LatestMatch       *TrafficInsightsMatch `json:"latest_match,omitempty"`
	SampleDomain      string                `json:"sample_domain,omitempty"`
	SampleIP          string                `json:"sample_ip,omitempty"`
	SampleProcess     string                `json:"sample_process,omitempty"`
	SampleSourceIP    string                `json:"sample_source_ip,omitempty"`
}

type TrafficInsightsSummary struct {
	TotalUploadBytes   int64 `json:"total_upload_bytes"`
	TotalDownloadBytes int64 `json:"total_download_bytes"`
	TotalConnections   int64 `json:"total_connections"`
	ActiveConnections  int64 `json:"active_connections"`
	BlockedConnections int64 `json:"blocked_connections"`
	ProxyBytes         int64 `json:"proxy_bytes"`
	DirectBytes        int64 `json:"direct_bytes"`
	Evicted            bool  `json:"evicted"`
	StartedAt          int64 `json:"started_at"`
}

type TrafficInsightsResponse struct {
	CoreRunning bool                   `json:"core_running"`
	Dimension   string                 `json:"dimension"`
	Direction   string                 `json:"direction"`
	Summary     TrafficInsightsSummary `json:"summary"`
	Rows        []TrafficInsightsRow   `json:"rows"`
}
