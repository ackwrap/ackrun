package model

const (
	MCPAccessModeReadOnly = "read_only"
	MCPAccessModeControl  = "control"
	MCPAccessModeFull     = "full"

	MCPToolProfileCompact = "compact"
	MCPToolProfileFull    = "full"
)

type MCPPolicy struct {
	AccessMode  string `json:"access_mode"`
	ToolProfile string `json:"tool_profile"`
}

type MCPSettings struct {
	Enabled         bool   `json:"enabled"`
	TokenConfigured bool   `json:"token_configured"`
	EndpointPath    string `json:"endpoint_path"`
	AccessMode      string `json:"access_mode"`
	ToolProfile     string `json:"tool_profile"`
	Token           string `json:"token,omitempty"`
}

type MCPSettingsRequest struct {
	Enabled       bool   `json:"enabled"`
	Token         string `json:"token"`
	GenerateToken bool   `json:"generate_token"`
	AccessMode    string `json:"access_mode"`
	ToolProfile   string `json:"tool_profile"`
}
