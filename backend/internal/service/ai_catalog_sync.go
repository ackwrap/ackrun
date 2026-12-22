//go:build with_ai

package service

import (
	"context"
	"encoding/json"
	"io"
	"math"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

const DefaultOpenCatalogURL = "https://openrouter.ai/api/v1/models"

func validModelAPIFormat(v string) bool {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "", "chat", "responses", "messages", "gemini":
		return true
	default:
		return false
	}
}

func validCatalogSourceURL(raw string) (string, bool) {
	uStr := strings.TrimSpace(raw)
	if uStr == "" {
		return DefaultOpenCatalogURL, true
	}
	if len(uStr) > 2048 {
		return "", false
	}
	u, err := url.Parse(uStr)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Fragment != "" {
		return "", false
	}
	if u.Scheme == "https" {
		return u.String(), true
	}
	if u.Scheme == "http" && gateway.IsLocalProvider(u.Hostname()) {
		return u.String(), true
	}
	return "", false
}

type openCatalogEntry struct {
	ID            string
	ContextWindow int
	Tools         bool
	Vision        bool
	Reasoning     bool
	InputPrice    *float64
	OutputPrice   *float64
	CacheRead     *float64
	CacheWrite    *float64
}

func parseOpenCatalogPayload(raw []byte) ([]openCatalogEntry, bool) {
	var doc struct {
		Data []struct {
			ID                  string   `json:"id"`
			ContextLength       int      `json:"context_length"`
			SupportedParameters []string `json:"supported_parameters"`
			Architecture        *struct {
				InputModalities []string `json:"input_modalities"`
			} `json:"architecture"`
			Pricing *struct {
				Prompt          json.RawMessage `json:"prompt"`
				Completion      json.RawMessage `json:"completion"`
				InputCacheRead  json.RawMessage `json:"input_cache_read"`
				InputCacheWrite json.RawMessage `json:"input_cache_write"`
			} `json:"pricing"`
		} `json:"data"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || doc.Data == nil {
		return nil, false
	}
	out := make([]openCatalogEntry, 0, len(doc.Data))
	for _, item := range doc.Data {
		id := strings.TrimSpace(item.ID)
		if id == "" {
			continue
		}
		entry := openCatalogEntry{
			ID:            id,
			ContextWindow: max(0, item.ContextLength),
		}
		for _, p := range item.SupportedParameters {
			lp := strings.ToLower(strings.TrimSpace(p))
			switch lp {
			case "tools", "tool_choice":
				entry.Tools = true
			case "reasoning", "include_reasoning":
				entry.Reasoning = true
			}
		}
		if item.Architecture != nil {
			for _, m := range item.Architecture.InputModalities {
				if strings.EqualFold(strings.TrimSpace(m), "image") {
					entry.Vision = true
					break
				}
			}
		}
		if item.Pricing != nil {
			entry.InputPrice = parsePerTokenToPer1M(item.Pricing.Prompt)
			entry.OutputPrice = parsePerTokenToPer1M(item.Pricing.Completion)
			entry.CacheRead = parsePerTokenToPer1M(item.Pricing.InputCacheRead)
			entry.CacheWrite = parsePerTokenToPer1M(item.Pricing.InputCacheWrite)
		}
		out = append(out, entry)
	}
	return out, true
}

func parsePerTokenToPer1M(raw json.RawMessage) *float64 {
	s := strings.TrimSpace(string(raw))
	if s == "" || s == "null" {
		return nil
	}
	var strVal string
	var f float64
	var err error
	if json.Unmarshal(raw, &strVal) == nil {
		strVal = strings.TrimSpace(strVal)
		if strVal == "" {
			return nil
		}
		f, err = strconv.ParseFloat(strVal, 64)
	} else {
		err = json.Unmarshal(raw, &f)
	}
	if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f < 0 {
		return nil
	}
	// OpenRouter reports USD per token (e.g. "0.000003" = $3 / 1M tokens).
	per1M := math.Round(f*1e6*1e6) / 1e6
	if per1M > 1e6 {
		return nil
	}
	return &per1M
}

func normalizeCatalogMatchKey(id string) string {
	s := strings.ToLower(strings.TrimSpace(id))
	if idx := strings.LastIndex(s, "/"); idx >= 0 && idx+1 < len(s) {
		s = s[idx+1:]
	}
	// Strip provider-specific tags like ":free" or ":extended".
	if idx := strings.Index(s, ":"); idx > 0 {
		s = s[:idx]
	}
	return strings.ReplaceAll(s, ".", "-")
}

func matchOpenCatalogEntry(localID string, exact map[string]openCatalogEntry, lower map[string]openCatalogEntry, norm map[string]openCatalogEntry) (openCatalogEntry, bool) {
	if e, ok := exact[localID]; ok {
		return e, true
	}
	low := strings.ToLower(strings.TrimSpace(localID))
	if e, ok := lower[low]; ok {
		return e, true
	}
	if e, ok := norm[normalizeCatalogMatchKey(localID)]; ok {
		return e, true
	}
	return openCatalogEntry{}, false
}

func catalogSpecChanged(a, b model.AIModelSpec) bool {
	if a.ContextWindow != b.ContextWindow ||
		a.SupportsTools != b.SupportsTools ||
		a.SupportsVision != b.SupportsVision ||
		a.SupportsReasoning != b.SupportsReasoning {
		return true
	}
	return !sameSpecRates(a, b)
}

func mergeCatalogEntry(current model.AIModelSpec, remote openCatalogEntry) model.AIModelSpec {
	next := current
	if remote.ContextWindow > 0 {
		next.ContextWindow = remote.ContextWindow
	}
	if remote.Tools {
		next.SupportsTools = true
	}
	if remote.Vision {
		next.SupportsVision = true
	}
	if remote.Reasoning {
		next.SupportsReasoning = true
	}
	fieldSet := map[string]bool{}
	for _, f := range next.PriceFields {
		fieldSet[f] = true
	}
	if remote.InputPrice != nil {
		next.InputPrice = *remote.InputPrice
		fieldSet["input"] = true
	}
	if remote.OutputPrice != nil {
		next.OutputPrice = *remote.OutputPrice
		fieldSet["output"] = true
	}
	if remote.CacheRead != nil {
		next.CacheReadPrice = *remote.CacheRead
		fieldSet["cache_read"] = true
	}
	if remote.CacheWrite != nil {
		next.CacheWritePrice = *remote.CacheWrite
		fieldSet["cache_write"] = true
	}
	var fields []string
	for _, name := range []string{"input", "output", "cache_read", "cache_write"} {
		if fieldSet[name] {
			fields = append(fields, name)
		}
	}
	next.PriceFields = fields
	return next
}

// Bind the preview only to catalog inputs. Account rotation and unrelated
// workspace activity must not invalidate a catalog review.
func catalogRevision(p *model.AIProvider) string {
	return aiDigest([]any{
		p.ID, p.Protocol, p.BaseURL, p.Models, p.ModelCatalog,
		p.PriceFields, p.PriceUpdatedAt, p.InputPrice, p.OutputPrice, p.CacheReadPrice, p.CacheWritePrice,
	})
}

// PreviewCatalogSync fetches an open model metadata/pricing catalog via the
// active AI network exit and computes a non-destructive diff preview against
// the target provider's saved models.
func (a *AIGateway) PreviewCatalogSync(ctx context.Context, providerID, sourceURL string) (map[string]any, string) {
	uStr, ok := validCatalogSourceURL(sourceURL)
	if !ok {
		return nil, "AI_INVALID"
	}
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return nil, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		a.mu.Unlock()
		return nil, "AI_STORE"
	}
	p := aiProvider(w, strings.TrimSpace(providerID))
	if p == nil {
		a.mu.Unlock()
		return nil, "AI_CHANGED"
	}
	providerCopy := *p
	providerCopy.Models = slices.Clone(p.Models)
	providerCopy.ModelCatalog = slices.Clone(p.ModelCatalog)
	revision := catalogRevision(&providerCopy)
	transport := a.network.provider(providerCopy.ID)
	a.mu.Unlock()

	reqCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, uStr, nil)
	if err != nil {
		return nil, "AI_INVALID"
	}
	req.Header.Set("Accept", "application/json")
	client := &http.Client{
		Transport:     transport,
		Timeout:       12 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := client.Do(req)
	if err != nil {
		if code := gateway.NetworkErrorCode(err); code != "" {
			return nil, code
		}
		if reqCtx.Err() == context.DeadlineExceeded {
			return nil, "AI_NETWORK_TIMEOUT"
		}
		return nil, "AI_CATALOG_FAILED"
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, "AI_CATALOG_FAILED"
	}
	const maxCatalogBytes = 16 << 20
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxCatalogBytes+1))
	if err != nil || len(body) > maxCatalogBytes {
		return nil, "AI_CATALOG_FAILED"
	}
	entries, ok := parseOpenCatalogPayload(body)
	if !ok {
		return nil, "AI_CATALOG_FORMAT"
	}

	exact := make(map[string]openCatalogEntry, len(entries))
	lower := make(map[string]openCatalogEntry, len(entries))
	norm := make(map[string]openCatalogEntry, len(entries))
	for _, e := range entries {
		exact[e.ID] = e
		low := strings.ToLower(e.ID)
		if _, exists := lower[low]; !exists {
			lower[low] = e
		}
		nk := normalizeCatalogMatchKey(e.ID)
		if _, exists := norm[nk]; !exists {
			norm[nk] = e
		}
	}

	specMap := make(map[string]model.AIModelSpec, len(providerCopy.ModelCatalog))
	for _, sp := range providerCopy.ModelCatalog {
		specMap[sp.ID] = sp
	}
	modelIDs := slices.Clone(providerCopy.Models)
	for _, sp := range providerCopy.ModelCatalog {
		if !slices.Contains(modelIDs, sp.ID) {
			modelIDs = append(modelIDs, sp.ID)
		}
	}

	preview := model.AICatalogSyncPreview{
		Revision:     revision,
		Source:       uStr,
		ProviderID:   providerCopy.ID,
		ProviderName: providerCopy.Name,
		FetchedCount: len(entries),
		Items:        []model.AICatalogSyncItem{},
	}
	for _, mid := range modelIDs {
		remote, matched := matchOpenCatalogEntry(mid, exact, lower, norm)
		if !matched {
			continue
		}
		cur, exists := specMap[mid]
		if !exists {
			cur = model.AIModelSpec{ID: mid}
		}
		prop := mergeCatalogEntry(cur, remote)
		changed := catalogSpecChanged(cur, prop)
		preview.MatchedCount++
		if changed {
			preview.ChangedCount++
		}
		preview.Items = append(preview.Items, model.AICatalogSyncItem{
			ModelID:  mid,
			RemoteID: remote.ID,
			Changed:  changed,
			Current:  cur,
			Proposed: prop,
		})
	}
	return map[string]any{"catalog_sync": preview}, ""
}

func (a *AIGateway) applyCatalogSyncLocked(w *model.AIWorkspace, edit model.AIEdit) string {
	p := aiProvider(w, strings.TrimSpace(edit.ID))
	if p == nil || edit.CatalogRevision != catalogRevision(p) {
		return "AI_PLAN_CHANGED"
	}
	if len(edit.ModelCatalog) == 0 || len(edit.ModelCatalog) > 128 {
		return "AI_INVALID"
	}
	// Validate membership before merging anything. A catalog sync may only
	// update existing models, never recreate a model removed by another edit.
	seen := make(map[string]bool, len(edit.ModelCatalog))
	for _, sp := range edit.ModelCatalog {
		id := strings.TrimSpace(sp.ID)
		if seen[id] {
			return "AI_INVALID"
		}
		if !slices.Contains(p.Models, id) && !slices.ContainsFunc(p.ModelCatalog, func(v model.AIModelSpec) bool { return v.ID == id }) {
			return "AI_PLAN_CHANGED"
		}
		seen[id] = true
	}
	now := time.Now().UnixMilli()
	updated := 0
	for _, incoming := range edit.ModelCatalog {
		sp := incoming
		sp.ID = strings.TrimSpace(sp.ID)
		sp.Alias = strings.TrimSpace(sp.Alias)
		sp.APIFormat = strings.ToLower(strings.TrimSpace(sp.APIFormat))
		if !aiName(sp.ID, 256) || !validModelAPIFormat(sp.APIFormat) || !validPriceFields(sp.PriceFields) ||
			sp.ContextWindow < 0 || sp.ContextWindow > 100_000_000 ||
			sp.InputPrice < 0 || sp.OutputPrice < 0 || sp.CacheReadPrice < 0 || sp.CacheWritePrice < 0 ||
			sp.InputPrice > 1e6 || sp.OutputPrice > 1e6 || sp.CacheReadPrice > 1e6 || sp.CacheWritePrice > 1e6 {
			return "AI_INVALID"
		}
		idx := -1
		for i := range p.ModelCatalog {
			if p.ModelCatalog[i].ID == sp.ID {
				idx = i
				break
			}
		}
		if idx >= 0 {
			existing := p.ModelCatalog[idx]
			// Always preserve user's manual alias, api_format and disabled state.
			sp.Alias = existing.Alias
			sp.APIFormat = existing.APIFormat
			sp.Disabled = existing.Disabled
			if sameSpecRates(existing, sp) {
				sp.PriceUpdatedAt = existing.PriceUpdatedAt
			} else {
				sp.PriceUpdatedAt = now
			}
			p.ModelCatalog[idx] = sp
		} else {
			sp.Disabled = false
			sp.PriceUpdatedAt = now
			p.ModelCatalog = append(p.ModelCatalog, sp)
		}
		updated++
	}
	if a.db.SaveAIProvider(*p, nil, nil) != nil {
		return "AI_STORE"
	}
	if a.active != nil && a.active.Uses(p.ID) {
		st := a.active.Status()
		if plan, code := a.resolve(model.AIStart{Source: st.Source, Model: st.Model}); code == "" {
			a.active.RefreshPlan(plan)
		}
		a.syncGatewayRuntimeLocked()
	}
	logging.Info("ai.catalog.sync", "Applied open model catalog updates (provider=%s count=%d)", p.ID, updated)
	a.emit("ai.provider", map[string]any{"action": "catalog_sync_apply", "id": p.ID, "count": updated})
	return ""
}
