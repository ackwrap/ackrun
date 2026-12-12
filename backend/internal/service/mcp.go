package service

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"strings"
	"sync"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

const MCPEndpoint = "/mcp"

type MCPService struct {
	store *store.Store
	mu    sync.Mutex
}

func NewMCPService(db *store.Store) *MCPService { return &MCPService{store: db} }

func normalizeMCPAccessMode(mode string) (string, error) {
	switch strings.TrimSpace(mode) {
	case model.MCPAccessModeReadOnly:
		return model.MCPAccessModeReadOnly, nil
	case model.MCPAccessModeControl:
		return model.MCPAccessModeControl, nil
	case model.MCPAccessModeFull:
		return model.MCPAccessModeFull, nil
	default:
		return "", errors.New("MCP access mode must be read_only, control, or full")
	}
}

func normalizeMCPToolProfile(profile string) (string, error) {
	switch strings.TrimSpace(profile) {
	case model.MCPToolProfileCompact:
		return model.MCPToolProfileCompact, nil
	case model.MCPToolProfileFull:
		return model.MCPToolProfileFull, nil
	default:
		return "", errors.New("MCP tool profile must be compact or full")
	}
}

func storedMCPPolicy(cfg store.MCPConfig) model.MCPPolicy {
	legacyConfigured := cfg.Enabled || cfg.TokenHash != ""

	mode := strings.TrimSpace(cfg.AccessMode)
	if mode == "" {
		if legacyConfigured {
			mode = model.MCPAccessModeFull
		} else {
			mode = model.MCPAccessModeReadOnly
		}
	} else if normalized, err := normalizeMCPAccessMode(mode); err == nil {
		mode = normalized
	} else {
		mode = model.MCPAccessModeReadOnly
	}

	profile := strings.TrimSpace(cfg.ToolProfile)
	if profile == "" {
		if legacyConfigured {
			profile = model.MCPToolProfileFull
		} else {
			profile = model.MCPToolProfileCompact
		}
	} else if normalized, err := normalizeMCPToolProfile(profile); err == nil {
		profile = normalized
	} else {
		profile = model.MCPToolProfileCompact
	}

	return model.MCPPolicy{AccessMode: mode, ToolProfile: profile}
}

func (svc *MCPService) Settings() (*model.MCPSettings, error) {
	cfg, err := svc.store.GetMCPConfig()
	if err != nil {
		return nil, err
	}
	policy := storedMCPPolicy(cfg)
	return &model.MCPSettings{
		Enabled:         cfg.Enabled,
		TokenConfigured: cfg.TokenHash != "",
		EndpointPath:    MCPEndpoint,
		AccessMode:      policy.AccessMode,
		ToolProfile:     policy.ToolProfile,
	}, nil
}

func (svc *MCPService) UpdateSettings(request model.MCPSettingsRequest) (*model.MCPSettings, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	cfg, err := svc.store.GetMCPConfig()
	if err != nil {
		return nil, err
	}
	policy := storedMCPPolicy(cfg)
	if strings.TrimSpace(request.AccessMode) != "" {
		mode, err := normalizeMCPAccessMode(request.AccessMode)
		if err != nil {
			return nil, err
		}
		policy.AccessMode = mode
	}
	if strings.TrimSpace(request.ToolProfile) != "" {
		profile, err := normalizeMCPToolProfile(request.ToolProfile)
		if err != nil {
			return nil, err
		}
		policy.ToolProfile = profile
	}
	if request.GenerateToken && request.Token != "" {
		return nil, errors.New("Automatically Generate and Customise Token")
	}
	token := request.Token
	if request.GenerateToken {
		var random [32]byte
		if _, err := rand.Read(random[:]); err != nil {
			return nil, errors.New("Failed to generate MCP Token")
		}
		token = base64.RawURLEncoding.EncodeToString(random[:])
	}
	if token != "" {
		if len(token) < 32 || len(token) > 256 || strings.IndexFunc(token, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
			return nil, errors.New("Token must be 32 to 256 bits of ASCII characters")
		}
		hash := sha256.Sum256([]byte(token))
		cfg.TokenHash = hex.EncodeToString(hash[:])
	}
	if request.Enabled && cfg.TokenHash == "" {
		return nil, errors.New("Please generate or set up Token before enabling MCP")
	}
	cfg.Enabled = request.Enabled
	cfg.AccessMode = policy.AccessMode
	cfg.ToolProfile = policy.ToolProfile
	if err := svc.store.SetMCPConfig(cfg); err != nil {
		return nil, err
	}
	logging.Info("mcp.settings", "Update Ackrun MCP Configuration: availabled=%t token_changed=%t access_mode=%s tool_profile=%s", cfg.Enabled, token != "", cfg.AccessMode, cfg.ToolProfile)
	return &model.MCPSettings{
		Enabled:         cfg.Enabled,
		TokenConfigured: cfg.TokenHash != "",
		EndpointPath:    MCPEndpoint,
		AccessMode:      policy.AccessMode,
		ToolProfile:     policy.ToolProfile,
		Token:           token,
	}, nil
}

func (svc *MCPService) Authenticate(token string) (enabled, authenticated bool, err error) {
	enabled, authenticated, _, err = svc.AuthenticateSession(token)
	return enabled, authenticated, err
}

func (svc *MCPService) AuthenticateSession(token string) (enabled, authenticated bool, policy model.MCPPolicy, err error) {
	cfg, err := svc.store.GetMCPConfig()
	if err != nil || !cfg.Enabled {
		return false, false, model.MCPPolicy{}, err
	}
	policy = storedMCPPolicy(cfg)
	expected, err := hex.DecodeString(cfg.TokenHash)
	if err != nil || len(expected) != sha256.Size {
		return true, false, policy, nil
	}
	actual := sha256.Sum256([]byte(token))
	return true, token != "" && subtle.ConstantTimeCompare(expected, actual[:]) == 1, policy, nil
}
