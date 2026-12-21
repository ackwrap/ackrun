//go:build with_ai

package gateway

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"sort"
	"strings"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/model"
)

func (e Entry) authorize(req *http.Request, version string) {
	if e.Provider.Protocol == "anthropic" {
		if version == "" {
			version = "2023-06-01"
		}
		req.Header.Set("Anthropic-Version", version)
		req.Header.Set("X-Api-Key", e.Key)
	} else if e.Key != "" {
		req.Header.Set("Authorization", "Bearer "+e.Key)
	}
}

// Models is an explicit management action. Do not count it as inference or
// return provider-specific metadata to the desktop.
func (s *Server) Models(parent context.Context) (model.AIModels, string) {
	var empty model.AIModels
	ctx, cancel := context.WithTimeout(parent, 6*time.Second)
	defer cancel()
	detach := context.AfterFunc(s.lifetime, cancel)
	defer detach()
	plan := s.plan.Load()
	entry := plan.Entries[0]
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, entry.Provider.BaseURL+"/models", nil)
	if err != nil {
		return empty, "AI_MODELS_FORMAT"
	}
	req.Header.Set("Accept", "application/json")
	entry.authorize(req, "")
	resp, err := s.client.Do(req)
	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return empty, "AI_MODELS_TIMEOUT"
		}
		return empty, "AI_MODELS_FAILED"
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case 200:
	case 401, 403:
		return empty, "AI_MODELS_AUTH"
	case 404, 405:
		return empty, "AI_MODELS_FORMAT"
	case 408, 504:
		return empty, "AI_MODELS_TIMEOUT"
	case 429:
		return empty, "AI_MODELS_LIMIT"
	default:
		return empty, "AI_MODELS_FAILED"
	}
	const limit = 2 << 20
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if ctx.Err() == context.DeadlineExceeded {
		return empty, "AI_MODELS_TIMEOUT"
	}
	if err != nil {
		return empty, "AI_MODELS_FAILED"
	}
	var page struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
		More bool `json:"has_more"`
	}
	if len(data) > limit || json.Unmarshal(data, &page) != nil || page.Data == nil {
		return empty, "AI_MODELS_FORMAT"
	}
	seen := make(map[string]bool)
	result := model.AIModels{Instance: s.instance, IDs: []string{}, More: page.More}
	for _, item := range page.Data {
		id := strings.TrimSpace(item.ID)
		if id == "" || len(id) > 256 || strings.IndexFunc(id, unicode.IsControl) >= 0 || seen[id] {
			continue
		}
		if len(result.IDs) == 2000 {
			result.More = true
			break
		}
		seen[id] = true
		result.IDs = append(result.IDs, id)
	}
	if len(page.Data) > 0 && len(result.IDs) == 0 {
		return empty, "AI_MODELS_FORMAT"
	}
	if s.plan.Load() != plan {
		return empty, "AI_CHANGED"
	}
	sort.Strings(result.IDs)
	return result, ""
}
