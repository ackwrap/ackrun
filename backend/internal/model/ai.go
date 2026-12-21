package model

type AIStart struct {
	Model  string `json:"model"`
	Source string `json:"source"`
	Port   int    `json:"port"`
}

type AIModels struct {
	Instance string   `json:"instance"`
	IDs      []string `json:"ids"`
	More     bool     `json:"more"`
}

type AIStatus struct {
	Model          string       `json:"model,omitempty"`
	Source         string       `json:"source,omitempty"`
	Workspace      *AIWorkspace `json:"workspace,omitempty"`
	WorkspaceError bool         `json:"workspace_error,omitempty"`
	Available      bool         `json:"available"`
	Running        bool         `json:"running"`
	Port           int          `json:"port,omitempty"`
	Protocol       string       `json:"protocol,omitempty"`
	Requests       int64        `json:"requests"`
	Failed         int64        `json:"failed"`
	Input          int64        `json:"input_tokens"`
	Output         int64        `json:"output_tokens"`
	CacheRead      int64        `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64        `json:"cache_write_tokens,omitempty"`
	Metered        int64        `json:"metered"`
	Instance       string            `json:"instance,omitempty"`
	Telemetry      *AIRouteTelemetry `json:"telemetry,omitempty"`
	// Returned only to the local caller that started this instance.
	AccessKey string `json:"access_key,omitempty"`
	// Returned once when a named gateway access key is created.
	CreatedKey string `json:"created_key,omitempty"`
}

type AIInFlightRequest struct {
	ID           string `json:"id"`
	Client       string `json:"client"`
	Route        string `json:"route,omitempty"`
	ProviderID   string `json:"provider_id"`
	ProviderName string `json:"provider_name"`
	Model        string `json:"model"`
	StartedAt    int64  `json:"started_at"`
	ElapsedMs    int64  `json:"elapsed_ms"`
	Attempt      int    `json:"attempt"`
}

type AIMemberHealth struct {
	SeatKey        string `json:"seat_key"`
	ProviderID     string `json:"provider_id"`
	ProviderName   string `json:"provider_name"`
	Model          string `json:"model"`
	RouteName      string `json:"route_name,omitempty"`
	State          string `json:"state"`
	CooldownSec    int    `json:"cooldown_sec,omitempty"`
	Paused         bool   `json:"paused,omitempty"`
	InFlight       int    `json:"in_flight,omitempty"`
	Hits           int64  `json:"hits"`
	Failed         int64  `json:"failed"`
	AvgLatencyMs   int64  `json:"avg_latency_ms,omitempty"`
	AvgFirstByteMs int64  `json:"avg_first_byte_ms,omitempty"`
}

type AIRouteDecision struct {
	Time             int64    `json:"time"`
	Client           string   `json:"client"`
	Route            string   `json:"route,omitempty"`
	Strategy         string   `json:"strategy"`
	RequestedModel   string   `json:"requested_model,omitempty"`
	SelectedProvider string   `json:"selected_provider"`
	SelectedModel    string   `json:"selected_model"`
	Attempts         int      `json:"attempts"`
	Status           int      `json:"status"`
	DurationMs       int64    `json:"duration_ms"`
	FailoverReason   string   `json:"failover_reason,omitempty"`
	Steps            []string `json:"steps,omitempty"`
}

type AIPrivacyStats struct {
	Scanned    int64            `json:"scanned"`
	Redacted   int64            `json:"redacted"`
	Blocked    int64            `json:"blocked"`
	HitsByRule map[string]int64 `json:"hits_by_rule,omitempty"`
}

type AIRouteTelemetry struct {
	Strategy  string              `json:"strategy,omitempty"`
	RouteName string              `json:"route_name,omitempty"`
	InFlight  []AIInFlightRequest `json:"in_flight"`
	Members   []AIMemberHealth    `json:"members"`
	Decisions []AIRouteDecision   `json:"decisions"`
	Privacy   *AIPrivacyStats     `json:"privacy,omitempty"`
}

type AIProviderTestRequest struct {
	ID string `json:"id"`
}

type AIProviderTestResult struct {
	OK         bool   `json:"ok"`
	Kind       string `json:"kind"`
	LatencyMs  int64  `json:"latency_ms"`
	StatusCode int    `json:"status_code,omitempty"`
	ModelCount int    `json:"model_count,omitempty"`
	Code       string `json:"code,omitempty"`
}

type AIModelSpec struct {
	ID                string  `json:"id"`
	Alias             string  `json:"alias,omitempty"`
	ContextWindow     int     `json:"context_window,omitempty"`
	SupportsTools     bool    `json:"supports_tools,omitempty"`
	SupportsVision    bool    `json:"supports_vision,omitempty"`
	SupportsReasoning bool    `json:"supports_reasoning,omitempty"`
	InputPrice        float64 `json:"input_price,omitempty"`
	OutputPrice       float64 `json:"output_price,omitempty"`
	CacheReadPrice    float64 `json:"cache_read_price,omitempty"`
	CacheWritePrice   float64 `json:"cache_write_price,omitempty"`
	Disabled          bool    `json:"disabled,omitempty"`
}

type AIProvider struct {
	ID              string        `json:"id"`
	Name            string        `json:"name"`
	Protocol        string        `json:"protocol"`
	BaseURL         string        `json:"base_url"`
	HasKey          bool          `json:"has_key"`
	Enabled         bool          `json:"enabled"`
	Models          []string      `json:"models"`
	ModelCatalog    []AIModelSpec `json:"model_catalog,omitempty"`
	InputPrice      float64       `json:"input_price"`
	OutputPrice     float64       `json:"output_price"`
	CacheReadPrice  float64       `json:"cache_read_price,omitempty"`
	CacheWritePrice float64       `json:"cache_write_price,omitempty"`
	TimeoutSec      int           `json:"timeout_sec,omitempty"`
}

type AITarget struct {
	Provider string `json:"provider"`
	Model    string `json:"model"`
	Weight   int    `json:"weight,omitempty"`
}
type AIRoute struct {
	ID       string     `json:"id"`
	Name     string     `json:"name"`
	Strategy string     `json:"strategy"`
	Members  []AITarget `json:"members"`
}
type AIClientBinding struct {
	Client          string            `json:"client"`
	Source          string            `json:"source,omitempty"`
	Model           string            `json:"model,omitempty"`
	ReasoningEffort string            `json:"reasoning_effort,omitempty"`
	SlotModels      map[string]string `json:"slot_models,omitempty"`
	Enabled         bool              `json:"enabled"`
}
type AIConfigProfile struct {
	ID            string            `json:"id"`
	Name          string            `json:"name"`
	Description   string            `json:"description,omitempty"`
	DefaultSource string            `json:"default_source,omitempty"`
	DefaultModel  string            `json:"default_model,omitempty"`
	Bindings      []AIClientBinding `json:"bindings,omitempty"`
	UpdatedAt     int64             `json:"updated_at,omitempty"`
}
type AIGatewayKey struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Prefix         string   `json:"prefix"`
	KeyHash        string   `json:"key_hash,omitempty"`
	AllowedClients []string `json:"allowed_clients,omitempty"`
	AllowedModels  []string `json:"allowed_models,omitempty"`
	DailyLimitUSD  float64  `json:"daily_limit_usd,omitempty"`
	DailyReqLimit  int      `json:"daily_req_limit,omitempty"`
	Enabled        bool     `json:"enabled"`
	CreatedAt      int64    `json:"created_at,omitempty"`
	LastUsedAt     int64    `json:"last_used_at,omitempty"`
}
type AIConditionRule struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	Enabled         bool   `json:"enabled"`
	Client          string `json:"client,omitempty"`
	HasImage        bool   `json:"has_image,omitempty"`
	HasReasoning    bool   `json:"has_reasoning,omitempty"`
	MinContextChars int    `json:"min_context_chars,omitempty"`
	TimeWindow      string `json:"time_window,omitempty"`
	TargetSource    string `json:"target_source"`
	TargetModel     string `json:"target_model,omitempty"`
}
type AIPrivacyRule struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Pattern string `json:"pattern"`
	Enabled bool   `json:"enabled"`
}
type AIPrivacyConfig struct {
	Enabled             bool            `json:"enabled"`
	Action              string          `json:"action,omitempty"`
	BuiltinAPIKeys      bool            `json:"builtin_api_keys,omitempty"`
	BuiltinPrivateKeys  bool            `json:"builtin_private_keys,omitempty"`
	BuiltinEmailPhone   bool            `json:"builtin_email_phone,omitempty"`
	CustomRules         []AIPrivacyRule `json:"custom_rules,omitempty"`
}
type AISettings struct {
	RetentionDays    int               `json:"retention_days"`
	DailyBudgetUSD   float64           `json:"daily_budget_usd,omitempty"`
	MonthlyBudgetUSD float64           `json:"monthly_budget_usd,omitempty"`
	ClientBindings   []AIClientBinding `json:"client_bindings,omitempty"`
	Profiles         []AIConfigProfile `json:"profiles,omitempty"`
	GatewayKeys      []AIGatewayKey    `json:"gateway_keys,omitempty"`
	ConditionRules   []AIConditionRule `json:"condition_rules,omitempty"`
	Privacy          AIPrivacyConfig   `json:"privacy,omitempty"`
}
type AIWorkspace struct {
	Providers []AIProvider `json:"providers"`
	Routes    []AIRoute    `json:"routes"`
	Settings  AISettings   `json:"settings"`
}
type AIEdit struct {
	Model         string          `json:"model"`
	ModelSpec     AIModelSpec     `json:"model_spec"`
	Action        string          `json:"action"`
	Provider      AIProvider      `json:"provider"`
	Route         AIRoute         `json:"route"`
	Settings      AISettings      `json:"settings"`
	ClientBinding AIClientBinding `json:"client_binding"`
	Profile       AIConfigProfile `json:"profile"`
	GatewayKey    AIGatewayKey    `json:"gateway_key"`
	ConditionRule AIConditionRule `json:"condition_rule"`
	Privacy       AIPrivacyConfig `json:"privacy"`
	ID            string          `json:"id"`
	APIKey        string          `json:"api_key"`
	ClearKey      bool            `json:"clear_key"`
	Paused        bool            `json:"paused,omitempty"`
}
type AIQuotaWindow struct {
	Name        string  `json:"name"`
	UsedPercent float64 `json:"used_percent"`
	Amount      float64 `json:"amount,omitempty"`
	Limit       float64 `json:"limit,omitempty"`
	Unit        string  `json:"unit,omitempty"`
	ResetsAt    int64   `json:"resets_at,omitempty"`
	Aside       bool    `json:"aside,omitempty"`
}
type AIProviderQuota struct {
	ProviderID   string          `json:"provider_id"`
	ProviderName string          `json:"provider_name"`
	Supported    bool            `json:"supported"`
	Plan         string          `json:"plan,omitempty"`
	Windows      []AIQuotaWindow `json:"windows,omitempty"`
	Error        string          `json:"error,omitempty"`
}
type AIQuotas struct {
	Providers []AIProviderQuota `json:"providers"`
}
type AIRequest struct {
	Time           int64   `json:"time"`
	Client         string  `json:"client,omitempty"`
	Protocol       string  `json:"protocol,omitempty"`
	Provider       string  `json:"provider"`
	Route          string  `json:"route"`
	RequestedModel string  `json:"requested_model,omitempty"`
	Model          string  `json:"model"`
	Path           string  `json:"path"`
	Status         int     `json:"status"`
	Duration       int64   `json:"duration_ms"`
	First          int64   `json:"first_byte_ms"`
	TokensPerSec   float64 `json:"tokens_per_sec,omitempty"`
	Input          int64   `json:"input_tokens"`
	Output         int64   `json:"output_tokens"`
	CacheRead      int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64   `json:"cache_write_tokens,omitempty"`
	Metered        bool    `json:"metered"`
	Cost           float64 `json:"cost"`
	Priced         bool    `json:"priced"`
	Attempts       int      `json:"attempts"`
	FailoverReason string   `json:"failover_reason,omitempty"`
	KeyName        string   `json:"key_name,omitempty"`
	DecisionSteps  []string `json:"decision_steps,omitempty"`
}
type AIDay struct {
	Day             string  `json:"day"`
	Count           int     `json:"count"`
	Failed          int     `json:"failed"`
	Input           int64   `json:"input_tokens"`
	Output          int64   `json:"output_tokens"`
	CacheRead       int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite      int64   `json:"cache_write_tokens,omitempty"`
	Cost            float64 `json:"cost"`
	Priced          int     `json:"priced"`
	Metered         int     `json:"metered"`
	FirstByteSum    int64   `json:"first_byte_sum_ms,omitempty"`
	FirstByteCount  int     `json:"first_byte_count,omitempty"`
	SpeedSum        float64 `json:"speed_sum,omitempty"`
	SpeedCount      int     `json:"speed_count,omitempty"`
}
type AIBreakdown struct {
	Key            string  `json:"key"`
	Count          int     `json:"count"`
	Failed         int     `json:"failed"`
	Failovers      int     `json:"failovers,omitempty"`
	Input          int64   `json:"input_tokens"`
	Output         int64   `json:"output_tokens"`
	CacheRead      int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64   `json:"cache_write_tokens,omitempty"`
	Cost           float64 `json:"cost"`
	AvgDurationMs  int64   `json:"avg_duration_ms,omitempty"`
	AvgFirstByteMs int64   `json:"avg_first_byte_ms,omitempty"`
	AvgSpeed       float64 `json:"avg_speed,omitempty"`
}
type AIHistory struct {
	Recent     []AIRequest   `json:"recent"`
	Days       []AIDay       `json:"days"`
	ByClient   []AIBreakdown `json:"by_client,omitempty"`
	ByModel    []AIBreakdown `json:"by_model,omitempty"`
	ByProvider []AIBreakdown `json:"by_provider,omitempty"`
	ByRoute    []AIBreakdown `json:"by_route,omitempty"`
}
