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
	Instance       string       `json:"instance,omitempty"`
	// Returned only to the local caller that started this instance.
	AccessKey string `json:"access_key,omitempty"`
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

type AIProvider struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Protocol    string   `json:"protocol"`
	BaseURL     string   `json:"base_url"`
	HasKey      bool     `json:"has_key"`
	Enabled     bool     `json:"enabled"`
	Models      []string `json:"models"`
	InputPrice  float64  `json:"input_price"`
	OutputPrice float64  `json:"output_price"`
}

type AITarget struct {
	Provider string `json:"provider"`
	Model    string `json:"model"`
}
type AIRoute struct {
	ID       string     `json:"id"`
	Name     string     `json:"name"`
	Strategy string     `json:"strategy"`
	Members  []AITarget `json:"members"`
}
type AIWorkspace struct {
	Providers []AIProvider `json:"providers"`
	Routes    []AIRoute    `json:"routes"`
}
type AIEdit struct {
	Model    string     `json:"model"`
	Action   string     `json:"action"`
	Provider AIProvider `json:"provider"`
	Route    AIRoute    `json:"route"`
	ID       string     `json:"id"`
	APIKey   string     `json:"api_key"`
	ClearKey bool       `json:"clear_key"`
}
type AIRequest struct {
	Time           int64   `json:"time"`
	Provider       string  `json:"provider"`
	Route          string  `json:"route"`
	Model          string  `json:"model"`
	Path           string  `json:"path"`
	Status         int     `json:"status"`
	Duration       int64   `json:"duration_ms"`
	First          int64   `json:"first_byte_ms"`
	Input          int64   `json:"input_tokens"`
	Output         int64   `json:"output_tokens"`
	CacheRead      int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite     int64   `json:"cache_write_tokens,omitempty"`
	Metered        bool    `json:"metered"`
	Cost           float64 `json:"cost"`
	Priced         bool    `json:"priced"`
	Attempts       int     `json:"attempts"`
	FailoverReason string  `json:"failover_reason,omitempty"`
}
type AIDay struct {
	Day        string  `json:"day"`
	Count      int     `json:"count"`
	Failed     int     `json:"failed"`
	Input      int64   `json:"input_tokens"`
	Output     int64   `json:"output_tokens"`
	CacheRead  int64   `json:"cache_read_tokens,omitempty"`
	CacheWrite int64   `json:"cache_write_tokens,omitempty"`
	Cost       float64 `json:"cost"`
	Priced     int     `json:"priced"`
	Metered    int     `json:"metered"`
}
type AIHistory struct {
	Recent []AIRequest `json:"recent"`
	Days   []AIDay     `json:"days"`
}
