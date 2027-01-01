package model

const MaxRouteRuleShareCodeSize = 1024 * 1024

type RouteRule struct {
	ID            int64    `json:"id"`
	Name          string   `json:"name"`
	Enabled       bool     `json:"enabled"`
	Priority      int      `json:"priority"`
	RuleType      string   `json:"rule_type"`
	Values        []string `json:"values"`
	DirectDomains []string `json:"direct_domains,omitempty"`
	Outbound      string   `json:"outbound"`
	Invert        bool     `json:"invert"`
	SystemKey     string   `json:"system_key,omitempty"`
	IsSystem      bool     `json:"is_system"`
	CreatedAt     int64    `json:"created_at"`
	UpdatedAt     int64    `json:"updated_at"`
}

type RouteRuleRequest struct {
	Name          string   `json:"name" binding:"required"`
	Enabled       bool     `json:"enabled"`
	Priority      int      `json:"priority"`
	RuleType      string   `json:"rule_type" binding:"required"`
	Values        []string `json:"values" binding:"required"`
	DirectDomains []string `json:"direct_domains,omitempty"`
	Outbound      string   `json:"outbound" binding:"required"`
	Invert        bool     `json:"invert"`
	// SystemKey is internal-only. User API requests must not set system rule identity.
	SystemKey string `json:"-"`
	// Strategy is committed with a new rule after the configuration dialog completes.
	Strategy *ProxyCollectionRequest `json:"strategy,omitempty"`
}

type RouteRuleReorderRequest struct {
	IDs []int64 `json:"ids" binding:"required"`
}

type RouteRulePreviewResponse struct {
	Rules    []map[string]any `json:"rules"`
	RuleSets []map[string]any `json:"rule_sets"`
	Final    string           `json:"final"`
}

type RouteRuleShareResponse struct {
	Code      string `json:"code"`
	RuleCount int    `json:"rule_count"`
}

type RouteRuleImportRequest struct {
	Code string `json:"code" binding:"required"`
}

type RouteRuleImportResponse struct {
	Success   bool   `json:"success"`
	Message   string `json:"message"`
	Created   int    `json:"created"`
	Updated   int    `json:"updated"`
	RuleCount int    `json:"rule_count"`
}

type RouteStrategyItem struct {
	DevicePolicy bool                      `json:"device_policy,omitempty"`
	RuleID       int64                     `json:"rule_id"`
	Name         string                    `json:"name"`
	Priority     int                       `json:"priority"`
	Kind         string                    `json:"kind"`
	Enabled      bool                      `json:"enabled"`
	ReadOnly     bool                      `json:"read_only"`
	OutboundTag  string                    `json:"outbound_tag"`
	Collection   *ProxyCollectionWithNodes `json:"collection,omitempty"`
}

type RouteRuleSubscription struct {
	ID              int64   `json:"id"`
	Name            string  `json:"name"`
	Enabled         bool    `json:"enabled"`
	Tag             string  `json:"tag"`
	URL             string  `json:"url"`
	Format          string  `json:"format"`
	UseProxy        bool    `json:"use_proxy"`
	SyncMode        string  `json:"sync_mode"`
	SyncTime        string  `json:"sync_time"`
	SyncWeekday     int     `json:"sync_weekday"`
	SyncStatus      string  `json:"sync_status"`
	SyncProgress    float64 `json:"sync_progress"`
	SyncError       string  `json:"sync_error"`
	LastSyncAt      int64   `json:"last_sync_at"`
	CachedPath      string  `json:"cached_path"`
	CachedUpdatedAt int64   `json:"cached_updated_at"`
	CreatedAt       int64   `json:"created_at"`
	UpdatedAt       int64   `json:"updated_at"`
}

type RouteRuleSubscriptionRequest struct {
	Name        string `json:"name" binding:"required"`
	Enabled     bool   `json:"enabled"`
	Tag         string `json:"tag"`
	URL         string `json:"url" binding:"required"`
	Format      string `json:"format"`
	UseProxy    bool   `json:"use_proxy"`
	SyncMode    string `json:"sync_mode"`
	SyncTime    string `json:"sync_time"`
	SyncWeekday int    `json:"sync_weekday"`
}

type SingboxRuleSetSource struct {
	Version int              `json:"version"`
	Rules   []map[string]any `json:"rules"`
}

// GeoRuleSetStatus contains only data needed to display a referenced category.
type GeoRuleSetStatus struct {
	Tag        string  `json:"tag"`
	RuleIDs    []int64 `json:"rule_ids"`
	References int     `json:"references"`
	Status     string  `json:"status"`
	Progress   int     `json:"progress,omitempty"`
	UpdatedAt  int64   `json:"updated_at,omitempty"`
	Error      string  `json:"error,omitempty"`
}

type GeoAsset struct {
	CatchUp         bool               `json:"catch_up"`
	SyncRules       bool               `json:"sync_rules"`
	NextSyncAt      int64              `json:"next_sync_at,omitempty"`
	RuleSets        []GeoRuleSetStatus `json:"rule_sets,omitempty"`
	ID              int64              `json:"id"`
	Name            string             `json:"name"`
	Type            string             `json:"type"`
	Source          string             `json:"source"`
	URL             string             `json:"url"`
	UseProxy        bool               `json:"use_proxy"`
	SyncMode        string             `json:"sync_mode"`
	SyncTime        string             `json:"sync_time"`
	SyncWeekday     int                `json:"sync_weekday"`
	SyncStatus      string             `json:"sync_status"`
	SyncError       string             `json:"sync_error"`
	LastSyncAt      int64              `json:"last_sync_at"`
	LocalPath       string             `json:"local_path"`
	Available       bool               `json:"available"`
	CachedUpdatedAt int64              `json:"cached_updated_at"`
	CreatedAt       int64              `json:"created_at"`
	UpdatedAt       int64              `json:"updated_at"`
}

type GeoAssetRequest struct {
	ApplyToAll  bool   `json:"apply_to_all,omitempty"`
	CatchUp     *bool  `json:"catch_up,omitempty"`
	SyncRules   *bool  `json:"sync_rules,omitempty"`
	URL         string `json:"url,omitempty"`
	UseProxy    bool   `json:"use_proxy"`
	SyncMode    string `json:"sync_mode"`
	SyncTime    string `json:"sync_time"`
	SyncWeekday int    `json:"sync_weekday"`
}

type GeoLookupAssetStatus struct {
	Type      string `json:"type"`
	Name      string `json:"name"`
	Ready     bool   `json:"ready"`
	LocalPath string `json:"local_path"`
	UpdatedAt int64  `json:"updated_at"`
	Error     string `json:"error"`
}

type GeoLookupResponse struct {
	Target         string                 `json:"target"`
	TargetType     string                 `json:"target_type"`
	DNSServer      string                 `json:"dns_server"`
	ResolvedIPs    []string               `json:"resolved_ips"`
	GeoAssets      []GeoLookupAssetStatus `json:"geo_assets"`
	Capabilities   []string               `json:"capabilities"`
	GeoIPMatches   []string               `json:"geoip_matches"`
	GeositeMatches []string               `json:"geosite_matches"`
	Message        string                 `json:"message"`
}

type GeoTagsResponse struct {
	Type    string   `json:"type"`
	Tags    []string `json:"tags"`
	Total   int      `json:"total"`
	Ready   bool     `json:"ready"`
	Message string   `json:"message"`
}

type GeoDomainItem struct {
	Type  string `json:"type"`
	Value string `json:"value"`
}

type GeoDomainsResponse struct {
	Tag         string          `json:"tag"`
	Items       []GeoDomainItem `json:"items"`
	Suggestions []string        `json:"suggestions"`
	Total       int             `json:"total"`
	Limit       int             `json:"limit"`
	Offset      int             `json:"offset"`
	Ready       bool            `json:"ready"`
	Message     string          `json:"message"`
}
