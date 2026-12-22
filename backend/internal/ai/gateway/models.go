//go:build with_ai

package gateway

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"sort"
	"strings"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/model"
)

var ErrExitUnavailable = errors.New("AI network exit unavailable")

func (e Entry) authorize(req *http.Request, version string) {
	switch e.Provider.Protocol {
	case "anthropic":
		if version == "" {
			version = "2023-06-01"
		}
		req.Header.Set("Anthropic-Version", version)
		req.Header.Set("X-Api-Key", e.Key)
	case "gemini":
		if e.Key != "" {
			req.Header.Set("x-goog-api-key", e.Key)
		}
	default:
		if e.Key != "" {
			req.Header.Set("Authorization", "Bearer "+e.Key)
		}
	}
}

func fetchModelsPage(ctx context.Context, client *http.Client, entry Entry, instance string) (model.AIModels, int, string) {
	var empty model.AIModels
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, entry.Provider.BaseURL+"/models", nil)
	if err != nil {
		return empty, 0, "AI_MODELS_FORMAT"
	}
	req.Header.Set("Accept", "application/json")
	if err := entry.authorizeRequest(ctx, req, nil, ""); err != nil {
		if code := NetworkErrorCode(err); code != "" {
			return empty, 0, code
		}
		return empty, 0, "AI_MODELS_AUTH"
	}
	resp, err := entry.do(client, req)
	if err != nil {
		if code := NetworkErrorCode(err); code != "" {
			return empty, 0, code
		}
		if ctx.Err() == context.DeadlineExceeded {
			return empty, 0, "AI_MODELS_TIMEOUT"
		}
		return empty, 0, "AI_MODELS_FAILED"
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case 200:
	case 401, 403:
		return empty, resp.StatusCode, "AI_MODELS_AUTH"
	case 404, 405:
		return empty, resp.StatusCode, "AI_MODELS_FORMAT"
	case 408, 504:
		return empty, resp.StatusCode, "AI_MODELS_TIMEOUT"
	case 429:
		return empty, resp.StatusCode, "AI_MODELS_LIMIT"
	default:
		return empty, resp.StatusCode, "AI_MODELS_FAILED"
	}
	const limit = 2 << 20
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if ctx.Err() == context.DeadlineExceeded {
		return empty, resp.StatusCode, "AI_MODELS_TIMEOUT"
	}
	if code := NetworkErrorCode(err); code != "" {
		return empty, resp.StatusCode, code
	}
	if err != nil {
		return empty, resp.StatusCode, "AI_MODELS_FAILED"
	}
	var page struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
		Models []struct {
			Name string `json:"name"`
		} `json:"models"`
		NextPageToken string `json:"nextPageToken"`
		More          bool   `json:"has_more"`
	}
	if len(data) > limit || json.Unmarshal(data, &page) != nil || (page.Data == nil && page.Models == nil) {
		return empty, resp.StatusCode, "AI_MODELS_FORMAT"
	}
	seen := make(map[string]bool)
	result := model.AIModels{Instance: instance, IDs: []string{}, More: page.More || page.NextPageToken != ""}
	rawIDs := make([]string, 0, len(page.Data)+len(page.Models))
	for _, item := range page.Data {
		rawIDs = append(rawIDs, item.ID)
	}
	for _, item := range page.Models {
		rawIDs = append(rawIDs, strings.TrimPrefix(item.Name, "models/"))
	}
	for _, rawID := range rawIDs {
		id := strings.TrimSpace(rawID)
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
	if len(rawIDs) > 0 && len(result.IDs) == 0 {
		return empty, resp.StatusCode, "AI_MODELS_FORMAT"
	}
	sort.Strings(result.IDs)
	return result, resp.StatusCode, ""
}

// ProbeProvider checks whether the provider's /models directory endpoint is
// reachable and accepts the saved credential. Directory success does not
// prove inference billing or model permissions.
func ProbeProvider(parent context.Context, entry Entry) model.AIProviderTestResult {
	started := time.Now()
	if !ValidProviderAccount(entry.Provider.BaseURL, entry.Provider.Protocol, entry.AccountKind, entry.Key, 0) {
		return model.AIProviderTestResult{
			OK:        false,
			Kind:      "directory",
			LatencyMs: time.Since(started).Milliseconds(),
			Code:      "AI_INVALID",
		}
	}
	ctx, cancel := context.WithTimeout(parent, 6*time.Second)
	defer cancel()
	client := &http.Client{
		Transport: &http.Transport{
			ForceAttemptHTTP2:     true,
			TLSHandshakeTimeout:   6 * time.Second,
			ResponseHeaderTimeout: 6 * time.Second,
		},
		Timeout:       6 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	defer client.CloseIdleConnections()
	trace := &model.AINetworkTrace{}
	models, statusCode, code := fetchModelsPage(WithNetworkTrace(ctx, trace), client, entry, "")
	return model.AIProviderTestResult{
		Network:    trace,
		OK:         code == "",
		Kind:       "directory",
		LatencyMs:  time.Since(started).Milliseconds(),
		StatusCode: statusCode,
		ModelCount: len(models.IDs),
		Models:     models.IDs,
		More:       models.More,
		Code:       code,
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
	leaf, ok := plan.FirstLeaf()
	if !ok {
		return empty, "AI_CHANGED"
	}
	entry, ok := leaf.SelectAccount(s.currentTime())
	if !ok {
		return empty, "AI_ACCOUNT_UNAVAILABLE"
	}
	result, _, code := fetchModelsPage(ctx, &s.client, entry, s.instance)
	if code != "" {
		return empty, code
	}
	if s.plan.Load() != plan {
		return empty, "AI_CHANGED"
	}
	return result, ""
}
