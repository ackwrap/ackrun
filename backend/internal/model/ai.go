package model

type AIStart struct {
	Instance string `json:"instance,omitempty"`
	Revision string `json:"switch_revision,omitempty"`
	Model    string `json:"model"`
	Source   string `json:"source"`
	Port     int    `json:"port"`
}

type AIModels struct {
	Instance string   `json:"instance"`
	IDs      []string `json:"ids"`
	More     bool     `json:"more"`
}

type AIStatus struct {
	SwitchRevision string            `json:"switch_revision,omitempty"`
	Budget         *AIBudget         `json:"budget,omitempty"`
	Alerts         []AIAlert         `json:"alerts,omitempty"`
	CanUndo        bool              `json:"can_undo,omitempty"`
	Model          string            `json:"model,omitempty"`
	Source         string            `json:"source,omitempty"`
	Workspace      *AIWorkspace      `json:"workspace,omitempty"`
	WorkspaceError bool              `json:"workspace_error,omitempty"`
	Available      bool              `json:"available"`
	Running        bool              `json:"running"`
	Port           int               `json:"port,omitempty"`
	Protocol       string            `json:"protocol,omitempty"`
	Requests       int64             `json:"requests"`
	Failed         int64             `json:"failed"`
	Input          int64             `json:"input_tokens"`
	Output         int64             `json:"output_tokens"`
	CacheRead      int64             `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64             `json:"cache_write_tokens,omitempty"`
	Metered        int64             `json:"metered"`
	Instance       string            `json:"instance,omitempty"`
	Telemetry      *AIRouteTelemetry `json:"telemetry,omitempty"`
	// Returned only to the local caller that started this instance.
	AccessKey string `json:"access_key,omitempty"`
	// Returned once when a named gateway access key is created or rotated.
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
	SeatKey           string   `json:"seat_key"`
	ProviderID        string   `json:"provider_id"`
	ProviderName      string   `json:"provider_name"`
	AccountID         string   `json:"account_id,omitempty"`
	AccountName       string   `json:"account_name,omitempty"`
	Model             string   `json:"model"`
	RouteName         string   `json:"route_name,omitempty"`
	RoutePath         []string `json:"route_path,omitempty"`
	State             string   `json:"state"`
	CooldownSec       int      `json:"cooldown_sec,omitempty"`
	Paused            bool     `json:"paused,omitempty"`
	InFlight          int      `json:"in_flight,omitempty"`
	Hits              int64    `json:"hits"`
	Failed            int64    `json:"failed"`
	AvgLatencyMs      int64    `json:"avg_latency_ms,omitempty"`
	AvgFirstByteMs    int64    `json:"avg_first_byte_ms,omitempty"`
	QuotaRemainingPct *float64 `json:"quota_remaining_pct,omitempty"`
	QuotaSummary      string   `json:"quota_summary,omitempty"`
	ContextWindow     int      `json:"context_window,omitempty"`
}

type AIRouteDecision struct {
	Time             int64    `json:"time"`
	Client           string   `json:"client"`
	Route            string   `json:"route,omitempty"`
	Strategy         string   `json:"strategy"`
	RequestedModel   string   `json:"requested_model,omitempty"`
	SelectedProvider string   `json:"selected_provider"`
	SelectedAccount  string   `json:"selected_account,omitempty"`
	SelectedModel    string   `json:"selected_model"`
	RoutePath        []string `json:"route_path,omitempty"`
	DetectedIntent   string   `json:"detected_intent,omitempty"`
	MatchedRule      string   `json:"matched_rule,omitempty"`
	Attempts         int      `json:"attempts"`
	Status           int      `json:"status"`
	DurationMs       int64    `json:"duration_ms"`
	FailoverReason   string   `json:"failover_reason,omitempty"`
	Steps            []string `json:"steps,omitempty"`
}

type AIRouteTopologyNode struct {
	ID                string                `json:"id"`
	Kind              string                `json:"kind"` // "route" or "target"
	Name              string                `json:"name"`
	Strategy          string                `json:"strategy,omitempty"`
	ProviderID        string                `json:"provider_id,omitempty"`
	AccountID         string                `json:"account_id,omitempty"`
	AccountName       string                `json:"account_name,omitempty"`
	Model             string                `json:"model,omitempty"`
	SeatKey           string                `json:"seat_key,omitempty"`
	State             string                `json:"state,omitempty"`
	CooldownSec       int                   `json:"cooldown_sec,omitempty"`
	Paused            bool                  `json:"paused,omitempty"`
	InFlight          int                   `json:"in_flight,omitempty"`
	Hits              int64                 `json:"hits,omitempty"`
	QuotaRemainingPct *float64              `json:"quota_remaining_pct,omitempty"`
	QuotaSummary      string                `json:"quota_summary,omitempty"`
	ContextWindow     int                   `json:"context_window,omitempty"`
	Children          []AIRouteTopologyNode `json:"children,omitempty"`
}

type AIPrivacyStats struct {
	Scanned    int64            `json:"scanned"`
	Redacted   int64            `json:"redacted"`
	Restored   int64            `json:"restored,omitempty"`
	Blocked    int64            `json:"blocked"`
	HitsByRule map[string]int64 `json:"hits_by_rule,omitempty"`
}

type AIRouteTelemetry struct {
	Strategy  string                `json:"strategy,omitempty"`
	RouteName string                `json:"route_name,omitempty"`
	InFlight  []AIInFlightRequest   `json:"in_flight"`
	Members   []AIMemberHealth      `json:"members"`
	Decisions []AIRouteDecision     `json:"decisions"`
	Tree      []AIRouteTopologyNode `json:"tree,omitempty"`
	Privacy   *AIPrivacyStats       `json:"privacy,omitempty"`
}

type AIProviderTestRequest struct {
	SyncModels bool   `json:"sync_models,omitempty"`
	ID         string `json:"id"`
	Protocol   string `json:"protocol,omitempty"`
	BaseURL    string `json:"base_url,omitempty"`
	APIKey     string `json:"api_key,omitempty"`
}

// AINetworkTrace contains display metadata only. Never persist a proxy URL,
// source address, outbound tag, probe IP or an underlying transport error.
type AINetworkTrace struct {
	Mode        string `json:"mode"`
	Name        string `json:"name,omitempty"`
	Group       string `json:"group,omitempty"`
	Actual      string `json:"actual,omitempty"`
	Node        string `json:"node,omitempty"`
	ActualGroup string `json:"actual_group,omitempty"`
	ConnectMS   *int64 `json:"connect_ms,omitempty"`
	Reused      bool   `json:"reused,omitempty"`
	Error       string `json:"error,omitempty"`
}

type AIProviderTestResult struct {
	Models     []string        `json:"models,omitempty"`
	Added      int             `json:"added,omitempty"`
	More       bool            `json:"more,omitempty"`
	Network    *AINetworkTrace `json:"network,omitempty"`
	OK         bool            `json:"ok"`
	Kind       string          `json:"kind"`
	LatencyMs  int64           `json:"latency_ms"`
	StatusCode int             `json:"status_code,omitempty"`
	ModelCount int             `json:"model_count,omitempty"`
	Code       string          `json:"code,omitempty"`
}

// AIAccount holds display metadata only. The key is stored separately.
type AIAccount struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Kind      string `json:"kind"`
	Enabled   bool   `json:"enabled"`
	Revision  int64  `json:"revision"`
	ExpiresAt int64  `json:"expires_at,omitempty"`
}

type AIAuthorization struct {
	AccountID  string `json:"account_id"`
	Revision   int64  `json:"revision"`
	Action     string `json:"action"`
	ProviderID string `json:"provider_id"`
	Name       string `json:"name"`
	FlowID     string `json:"flow_id"`
	Code       string `json:"code"`
}

// Each charge uses a snapshot of the effective USD per million token rates.
// nil is an unreported rate. A non-nil zero is an explicit free tier.
type AIRates struct {
	Input      *float64 `json:"input,omitempty"`
	Output     *float64 `json:"output,omitempty"`
	CacheRead  *float64 `json:"cache_read,omitempty"`
	CacheWrite *float64 `json:"cache_write,omitempty"`
}
type AIBilling struct {
	Rates         AIRates  `json:"rates"`
	ReportedInput int64    `json:"reported_input"`
	IncludedCache int64    `json:"included_cache"`
	EffectiveAt   int64    `json:"effective_at,omitempty"`
	CacheSavings  *float64 `json:"cache_savings,omitempty"`
}

type AIModelSpec struct {
	PriceFields       []string `json:"price_fields,omitempty"`
	PriceUpdatedAt    int64    `json:"price_updated_at,omitempty"`
	ID                string   `json:"id"`
	Alias             string   `json:"alias,omitempty"`
	APIFormat         string   `json:"api_format,omitempty"`
	ContextWindow     int      `json:"context_window,omitempty"`
	SupportsTools     bool     `json:"supports_tools,omitempty"`
	SupportsVision    bool     `json:"supports_vision,omitempty"`
	SupportsReasoning bool     `json:"supports_reasoning,omitempty"`
	InputPrice        float64  `json:"input_price,omitempty"`
	OutputPrice       float64  `json:"output_price,omitempty"`
	CacheReadPrice    float64  `json:"cache_read_price,omitempty"`
	CacheWritePrice   float64  `json:"cache_write_price,omitempty"`
	Disabled          bool     `json:"disabled,omitempty"`
}

type AICatalogSyncItem struct {
	ModelID  string      `json:"model_id"`
	RemoteID string      `json:"remote_id"`
	Changed  bool        `json:"changed"`
	Current  AIModelSpec `json:"current"`
	Proposed AIModelSpec `json:"proposed"`
}

type AICatalogSyncPreview struct {
	Revision     string              `json:"catalog_revision"`
	Source       string              `json:"source"`
	ProviderID   string              `json:"provider_id"`
	ProviderName string              `json:"provider_name"`
	FetchedCount int                 `json:"fetched_count"`
	MatchedCount int                 `json:"matched_count"`
	ChangedCount int                 `json:"changed_count"`
	Items        []AICatalogSyncItem `json:"items"`
}

// AIExit holds only a local selection. The running core owns all connection
// parameters. The zero value inherits on providers and means direct globally.
type AIExit struct {
	Mode    string `json:"mode,omitempty"`
	NodeUID string `json:"node_uid,omitempty"`
	Group   string `json:"group,omitempty"`
	Name    string `json:"name,omitempty"`
}

type AIProvider struct {
	NetworkExit      AIExit        `json:"network_exit,omitzero"`
	Accounts         []AIAccount   `json:"accounts,omitempty"`
	PreferredAccount string        `json:"preferred_account,omitempty"`
	RequiresAccount  bool          `json:"requires_account,omitempty"`
	PriceFields      []string      `json:"price_fields,omitempty"`
	PriceUpdatedAt   int64         `json:"price_updated_at,omitempty"`
	ID               string        `json:"id"`
	Name             string        `json:"name"`
	Protocol         string        `json:"protocol"`
	BaseURL          string        `json:"base_url"`
	HasKey           bool          `json:"has_key"`
	Enabled          bool          `json:"enabled"`
	Models           []string      `json:"models"`
	ModelCatalog     []AIModelSpec `json:"model_catalog,omitempty"`
	InputPrice       float64       `json:"input_price"`
	OutputPrice      float64       `json:"output_price"`
	CacheReadPrice   float64       `json:"cache_read_price,omitempty"`
	CacheWritePrice  float64       `json:"cache_write_price,omitempty"`
	TimeoutSec       int           `json:"timeout_sec,omitempty"`
}

type AITarget struct {
	Provider string `json:"provider,omitempty"`
	Route    string `json:"route,omitempty"`
	Model    string `json:"model,omitempty"`
	Weight   int    `json:"weight,omitempty"`
}
type AIRoute struct {
	ID       string     `json:"id"`
	Name     string     `json:"name"`
	Strategy string     `json:"strategy"`
	Members  []AITarget `json:"members"`
}
type AIAutoGroupSuggestion struct {
	Key           string     `json:"key"`
	SuggestedName string     `json:"suggested_name"`
	Strategy      string     `json:"strategy"`
	Members       []AITarget `json:"members"`
	ProviderNames []string   `json:"provider_names"`
	Exists        bool       `json:"exists"`
}

// AIProject stores launch preferences only. Paths never enter inference requests.
type AIProject struct {
	Pending         bool   `json:"pending,omitempty"`
	LaunchModel     string `json:"launch_model,omitempty"`
	ID              string `json:"id"`
	Name            string `json:"name"`
	Environment     string `json:"environment"`
	Directory       string `json:"directory"`
	Client          string `json:"client"`
	Source          string `json:"source,omitempty"`
	Model           string `json:"model,omitempty"`
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	Favorite        bool   `json:"favorite"`
	LastLaunch      int64  `json:"last_launch,omitempty"`
	Revision        int64  `json:"revision"`
}

type AIClientBinding struct {
	Client          string            `json:"client"`
	Source          string            `json:"source,omitempty"`
	Model           string            `json:"model,omitempty"`
	ReasoningEffort string            `json:"reasoning_effort,omitempty"`
	SlotModels      map[string]string `json:"slot_models,omitempty"`
	Enabled         bool              `json:"enabled"`
}

// Only non-secret options of clients already managed by this gateway.
type AIClientSnapshot struct {
	Client          string            `json:"client"`
	Model           string            `json:"model"`
	ReasoningEffort string            `json:"reasoning_effort,omitempty"`
	SlotModels      map[string]string `json:"slot_models,omitempty"`
}

type AIConfigProfile struct {
	Clients       []AIClientSnapshot `json:"clients,omitempty"`
	ID            string             `json:"id"`
	Name          string             `json:"name"`
	Description   string             `json:"description,omitempty"`
	DefaultSource string             `json:"default_source,omitempty"`
	DefaultModel  string             `json:"default_model,omitempty"`
	Bindings      []AIClientBinding  `json:"bindings,omitempty"`
	UpdatedAt     int64              `json:"updated_at,omitempty"`
}
type AIGatewayKey struct {
	TodayRequests  int      `json:"today_requests,omitempty"`
	TodayCost      float64  `json:"today_cost,omitempty"`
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
	IsCompact       bool   `json:"is_compact,omitempty"`
	MinContextChars int    `json:"min_context_chars,omitempty"`
	TimeWindow      string `json:"time_window,omitempty"`
	Weekdays        []int  `json:"weekdays,omitempty"`
	Project         string `json:"project,omitempty"`
	Intent          string `json:"intent,omitempty"`
	TargetSource    string `json:"target_source"`
	TargetModel     string `json:"target_model,omitempty"`
}
type AIIntentConfig struct {
	Enabled          bool              `json:"enabled"`
	Mode             string            `json:"mode,omitempty"`
	ClassifierSource string            `json:"classifier_source,omitempty"`
	ClassifierModel  string            `json:"classifier_model,omitempty"`
	TimeoutMs        int               `json:"timeout_ms,omitempty"`
	IntentTargets    map[string]string `json:"intent_targets,omitempty"`
}
type AIRouteSimulationRequest struct {
	SessionID      string `json:"session_id,omitempty"`
	Source         string `json:"source,omitempty"`
	Model          string `json:"model,omitempty"`
	Client         string `json:"client,omitempty"`
	RequestedModel string `json:"requested_model,omitempty"`
	Project        string `json:"project,omitempty"`
	SampleText     string `json:"sample_text,omitempty"`
	HasImage       bool   `json:"has_image,omitempty"`
	HasReasoning   bool   `json:"has_reasoning,omitempty"`
	IsCompact      bool   `json:"is_compact,omitempty"`
	ContextChars   int    `json:"context_chars,omitempty"`
	TimeHM         string `json:"time_hm,omitempty"`
	Weekday        int    `json:"weekday"` // -1 or omitted: use local weekday; 0..6: Sun..Sat
	HasWeekday     bool   `json:"has_weekday,omitempty"`
}
type AIRouteSimCandidate struct {
	Rank              int      `json:"rank"`
	Selected          bool     `json:"selected"`
	Eliminated        bool     `json:"eliminated"`
	ProviderID        string   `json:"provider_id"`
	ProviderName      string   `json:"provider_name"`
	AccountID         string   `json:"account_id,omitempty"`
	AccountName       string   `json:"account_name,omitempty"`
	Model             string   `json:"model"`
	APIFormat         string   `json:"api_format,omitempty"`
	RoutePath         []string `json:"route_path,omitempty"`
	State             string   `json:"state"`
	Reason            string   `json:"reason"`
	QuotaRemainingPct *float64 `json:"quota_remaining_pct,omitempty"`
	QuotaSummary      string   `json:"quota_summary,omitempty"`
	ContextWindow     int      `json:"context_window,omitempty"`
	EstCostPer1M      *float64 `json:"est_cost_per_1m,omitempty"`
	AvgLatencyMs      int64    `json:"avg_latency_ms,omitempty"`
	CooldownSec       int      `json:"cooldown_sec,omitempty"`
}
type AIRouteSimulationResult struct {
	MatchedRule     string                `json:"matched_rule,omitempty"`
	DetectedIntent  string                `json:"detected_intent,omitempty"`
	IntentSource    string                `json:"intent_source,omitempty"`
	EstimatedTokens int                   `json:"estimated_tokens"`
	EffectiveRoute  string                `json:"effective_route"`
	Strategy        string                `json:"strategy"`
	Error           string                `json:"error,omitempty"`
	Candidates      []AIRouteSimCandidate `json:"candidates"`
	FallbackPath    []string              `json:"fallback_path"`
	Steps           []string              `json:"steps"`
}
type AIPrivacyRule struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Pattern string `json:"pattern"`
	Enabled bool   `json:"enabled"`
}
type AIPrivacyConfig struct {
	Enabled            bool            `json:"enabled"`
	Action             string          `json:"action,omitempty"`
	BuiltinAPIKeys     bool            `json:"builtin_api_keys,omitempty"`
	BuiltinPrivateKeys bool            `json:"builtin_private_keys,omitempty"`
	BuiltinEmailPhone  bool            `json:"builtin_email_phone,omitempty"`
	CustomRules        []AIPrivacyRule `json:"custom_rules,omitempty"`
}
type AIWarmupRule struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	ProviderID      string `json:"provider_id"`
	AccountID       string `json:"account_id,omitempty"`
	Model           string `json:"model"`
	ScheduleHM      string `json:"schedule_hm,omitempty"`
	IntervalMinutes int    `json:"interval_minutes,omitempty"`
	Enabled         bool   `json:"enabled"`
	LastRunAt       int64  `json:"last_run_at,omitempty"`
	LastStatus      string `json:"last_status,omitempty"`
	LastError       string `json:"last_error,omitempty"`
}

type AIWarmupSettings struct {
	Enabled bool           `json:"enabled"`
	Rules   []AIWarmupRule `json:"rules,omitempty"`
}

type AISettings struct {
	NetworkExit      AIExit            `json:"network_exit,omitzero"`
	Alerts           AIAlertSettings   `json:"alerts"`
	Warmup           AIWarmupSettings  `json:"warmup,omitzero"`
	Projects         []AIProject       `json:"projects,omitempty"`
	Favorites        []string          `json:"favorites,omitempty"`
	RecentModels     []string          `json:"recent_models,omitempty"`
	RetentionDays    int               `json:"retention_days"`
	DailyBudgetUSD   float64           `json:"daily_budget_usd,omitempty"`
	MonthlyBudgetUSD float64           `json:"monthly_budget_usd,omitempty"`
	ClientBindings   []AIClientBinding `json:"client_bindings,omitempty"`
	Profiles         []AIConfigProfile `json:"profiles,omitempty"`
	GatewayKeys      []AIGatewayKey    `json:"gateway_keys,omitempty"`
	ConditionRules   []AIConditionRule `json:"condition_rules,omitempty"`
	Intent           AIIntentConfig    `json:"intent,omitempty"`
	Privacy          AIPrivacyConfig   `json:"privacy,omitempty"`
}
type AIWorkspace struct {
	Providers []AIProvider `json:"providers"`
	Routes    []AIRoute    `json:"routes"`
	Settings  AISettings   `json:"settings"`
}
type AIEdit struct {
	NetworkExit     AIExit                    `json:"network_exit,omitzero"`
	SwitchRevision  string                    `json:"switch_revision,omitempty"`
	Resource        AIResource                `json:"resource,omitempty"`
	ResourceEnv     string                    `json:"resource_env,omitempty"`
	ResourceChanges []AIResourceBinding       `json:"resource_changes,omitempty"`
	ResumeSession   string                    `json:"resume_session,omitempty"`
	Project         AIProject                 `json:"project"`
	Account         AIAccount                 `json:"account"`
	Instance        string                    `json:"instance,omitempty"`
	UpdatedAt       int64                     `json:"updated_at,omitempty"`
	Position        int                       `json:"position,omitempty"`
	Sample          string                    `json:"sample,omitempty"`
	Model           string                    `json:"model"`
	ModelSpec       AIModelSpec               `json:"model_spec"`
	ModelCatalog    []AIModelSpec             `json:"model_catalog,omitempty"`
	CatalogRevision string                    `json:"catalog_revision,omitempty"`
	Action          string                    `json:"action"`
	Provider        AIProvider                `json:"provider"`
	Route           AIRoute                   `json:"route"`
	Settings        AISettings                `json:"settings"`
	ClientBinding   AIClientBinding           `json:"client_binding"`
	Profile         AIConfigProfile           `json:"profile"`
	GatewayKey      AIGatewayKey              `json:"gateway_key"`
	ConditionRule   AIConditionRule           `json:"condition_rule"`
	Intent          AIIntentConfig            `json:"intent"`
	Privacy         AIPrivacyConfig           `json:"privacy"`
	Warmup          AIWarmupSettings          `json:"warmup,omitzero"`
	Simulation      *AIRouteSimulationRequest `json:"simulation,omitempty"`
	ID              string                    `json:"id"`
	APIKey          string                    `json:"api_key"`
	ClearKey        bool                      `json:"clear_key"`
	Paused          bool                      `json:"paused,omitempty"`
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
	AccountRevision int64           `json:"account_revision,omitempty"`
	AccountID       string          `json:"account_id,omitempty"`
	AccountName     string          `json:"account_name,omitempty"`
	CheckedAt       int64           `json:"checked_at,omitempty"`
	ExpiresAt       int64           `json:"expires_at,omitempty"`
	ProviderID      string          `json:"provider_id"`
	ProviderName    string          `json:"provider_name"`
	Supported       bool            `json:"supported"`
	Plan            string          `json:"plan,omitempty"`
	Windows         []AIQuotaWindow `json:"windows,omitempty"`
	Error           string          `json:"error,omitempty"`
}
type AIQuotas struct {
	Providers []AIProviderQuota `json:"providers"`
}
type AIRequest struct {
	Network    *AINetworkTrace   `json:"network,omitempty"`
	SessionKey string            `json:"session_key,omitempty"`
	ProjectID  string            `json:"project_id,omitempty"`
	Context    *AIRequestContext `json:"context,omitempty"`
	// A validated CLI conversation ID is only returned by explicit launch preview.
	ResumeID       string     `json:"-"`
	AccountID      string     `json:"account_id,omitempty"`
	AccountName    string     `json:"account_name,omitempty"`
	Billing        *AIBilling `json:"billing,omitempty"`
	RowID          int64      `json:"row_id,omitempty"`
	KeyID          string     `json:"key_id,omitempty"`
	Time           int64      `json:"time"`
	Client         string     `json:"client,omitempty"`
	Protocol       string     `json:"protocol,omitempty"`
	Provider       string     `json:"provider"`
	Route          string     `json:"route"`
	RequestedModel string     `json:"requested_model,omitempty"`
	Model          string     `json:"model"`
	Path           string     `json:"path"`
	Status         int        `json:"status"`
	Duration       int64      `json:"duration_ms"`
	First          int64      `json:"first_byte_ms"`
	TokensPerSec   float64    `json:"tokens_per_sec,omitempty"`
	Input          int64      `json:"input_tokens"`
	Output         int64      `json:"output_tokens"`
	CacheRead      int64      `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64      `json:"cache_write_tokens,omitempty"`
	Metered        bool       `json:"metered"`
	Cost           float64    `json:"cost"`
	Priced         bool       `json:"priced"`
	Attempts       int        `json:"attempts"`
	FailoverReason string     `json:"failover_reason,omitempty"`
	KeyName        string     `json:"key_name,omitempty"`
	DecisionSteps  []string   `json:"decision_steps,omitempty"`
}
type AIDay struct {
	CacheSavings   float64 `json:"cache_savings,omitempty"`
	SavingsKnown   int     `json:"savings_known,omitempty"`
	Day            string  `json:"day"`
	Count          int     `json:"count"`
	Failed         int     `json:"failed"`
	Input          int64   `json:"input_tokens"`
	Output         int64   `json:"output_tokens"`
	CacheRead      int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64   `json:"cache_write_tokens,omitempty"`
	Cost           float64 `json:"cost"`
	Priced         int     `json:"priced"`
	Metered        int     `json:"metered"`
	FirstByteSum   int64   `json:"first_byte_sum_ms,omitempty"`
	FirstByteCount int     `json:"first_byte_count,omitempty"`
	SpeedSum       float64 `json:"speed_sum,omitempty"`
	SpeedCount     int     `json:"speed_count,omitempty"`
}
type AIBreakdown struct {
	Label          string  `json:"label,omitempty"`
	Priced         int     `json:"priced"`
	Metered        int     `json:"metered"`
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
type AIHistoryFilter struct {
	View            string `json:"view,omitempty"`
	Client          string `json:"client,omitempty"`
	ProjectID       string `json:"project_id,omitempty"`
	SnapshotID      int64  `json:"snapshot_id,omitempty"`
	CompactionsOnly bool   `json:"compactions_only,omitempty"`
	Dimension       string `json:"dimension"`
	Value           string `json:"value"`
	Query           string `json:"query"`
	Failed          bool   `json:"failed"`
	BeforeTime      int64  `json:"before_time"`
	BeforeID        int64  `json:"before_id"`
	Limit           int    `json:"-"`
	PageOnly        bool   `json:"-"`
	SummaryDays     int    `json:"-"`
}
type AIHistory struct {
	Sessions   *AISessionPage `json:"sessions,omitempty"`
	ByAccount  []AIBreakdown  `json:"by_account,omitempty"`
	NextTime   int64          `json:"next_time,omitempty"`
	NextID     int64          `json:"next_id,omitempty"`
	ByKey      []AIBreakdown  `json:"by_key,omitempty"`
	Recent     []AIRequest    `json:"recent"`
	Days       []AIDay        `json:"days"`
	ByClient   []AIBreakdown  `json:"by_client,omitempty"`
	ByModel    []AIBreakdown  `json:"by_model,omitempty"`
	ByProvider []AIBreakdown  `json:"by_provider,omitempty"`
	ByRoute    []AIBreakdown  `json:"by_route,omitempty"`
}

type AILocalAgentMessage struct {
	Role string `json:"role"`
	Text string `json:"text"`
}

// AILocalUsageSlice is a per-model, local calendar day rollup. AtMs is
// an observation timestamp, never the file's modification time.
type AILocalUsageSlice struct {
	AtMs      int64   `json:"at_ms"`
	Model     string  `json:"model,omitempty"`
	Input     int64   `json:"input_tokens,omitempty"`
	Output    int64   `json:"output_tokens,omitempty"`
	Read      int64   `json:"cache_read_tokens,omitempty"`
	Write     int64   `json:"cache_write_tokens,omitempty"`
	Reasoning int64   `json:"reasoning_tokens,omitempty"`
	Calls     int     `json:"calls,omitempty"`
	Turns     int     `json:"turns,omitempty"`
	Tools     int     `json:"tool_calls,omitempty"`
	Cost      float64 `json:"estimated_cost_usd,omitempty"`
	Priced    bool    `json:"cost_known,omitempty"`
}

type AILocalAgentSession struct {
	CacheReported bool                `json:"cache_reported,omitempty"`
	MetadataOnly  bool                `json:"metadata_only,omitempty"`
	FileBytes     int64               `json:"file_bytes,omitempty"`
	Partial       bool                `json:"partial,omitempty"`
	SharedStore   bool                `json:"shared_store,omitempty"`
	Usage         []AILocalUsageSlice `json:"usage,omitempty"`
	Window        int64               `json:"context_window,omitempty"`
	LastInput     int64               `json:"last_input,omitempty"`
	PeakInput     int64               `json:"peak_input,omitempty"`
	PeakAt        int64               `json:"peak_at_ms,omitempty"`
	RepeatedTools int                 `json:"repeated_tools,omitempty"`
	RecentInputs  []int64             `json:"recent_inputs,omitempty"`
	Compactions   int                 `json:"compactions,omitempty"`

	Client           string                `json:"client"`
	SessionID        string                `json:"session_id"`
	Title            string                `json:"title"`
	ProjectName      string                `json:"project_name"`
	ProjectPath      string                `json:"project_path,omitempty"`
	GitBranch        string                `json:"git_branch,omitempty"`
	Model            string                `json:"model,omitempty"`
	Models           []string              `json:"models,omitempty"`
	InputTokens      int64                 `json:"input_tokens"`
	OutputTokens     int64                 `json:"output_tokens"`
	CacheReadTokens  int64                 `json:"cache_read_tokens"`
	CacheWriteTokens int64                 `json:"cache_write_tokens"`
	ReasoningTokens  int64                 `json:"reasoning_tokens"`
	EstimatedCostUSD float64               `json:"estimated_cost_usd"`
	CostKnown        bool                  `json:"cost_known"`
	Turns            int                   `json:"turns"`
	ToolCalls        int                   `json:"tool_calls"`
	StartedAtMs      int64                 `json:"started_at_ms"`
	UpdatedAtMs      int64                 `json:"updated_at_ms"`
	FilePath         string                `json:"file_path"`
	PreviewMessages  []AILocalAgentMessage `json:"preview_messages,omitempty"`
}
