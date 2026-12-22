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

const (
	DefaultOpenCatalogURL   = "https://models.dev/api.json"
	OpenRouterCatalogURL    = "https://openrouter.ai/api/v1/models"
	LiteLLMCdnCatalogURL    = "https://cdn.jsdelivr.net/gh/BerriAI/litellm@main/model_prices_and_context_window.json"
	LiteLLMGitHubCatalogURL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
)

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
	Provider      string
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
	if entries, ok := parseOpenRouterCatalog(raw); ok {
		return entries, true
	}
	if entries, ok := parseModelsDevCatalog(raw); ok {
		return entries, true
	}
	if entries, ok := parseLiteLLMCatalog(raw); ok {
		return entries, true
	}
	return nil, false
}

func parseOpenRouterCatalog(raw []byte) ([]openCatalogEntry, bool) {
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
		prov := ""
		if idx := strings.Index(id, "/"); idx > 0 {
			prov = strings.ToLower(strings.TrimSpace(id[:idx]))
		}
		entry := openCatalogEntry{
			ID:            id,
			Provider:      prov,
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

func parseModelsDevCatalog(raw []byte) ([]openCatalogEntry, bool) {
	var top map[string]struct {
		ID     string `json:"id"`
		Models map[string]struct {
			ID         string `json:"id"`
			ToolCall   bool   `json:"tool_call"`
			Reasoning  bool   `json:"reasoning"`
			Modalities *struct {
				Input []string `json:"input"`
			} `json:"modalities"`
			Limit *struct {
				Context int `json:"context"`
			} `json:"limit"`
			Cost *struct {
				Input      json.RawMessage `json:"input"`
				Output     json.RawMessage `json:"output"`
				CacheRead  json.RawMessage `json:"cache_read"`
				CacheWrite json.RawMessage `json:"cache_write"`
			} `json:"cost"`
		} `json:"models"`
	}
	if err := json.Unmarshal(raw, &top); err != nil || len(top) == 0 {
		return nil, false
	}
	providerKeys := make([]string, 0, len(top))
	hasModelsMap := false
	for k, v := range top {
		if v.Models != nil {
			hasModelsMap = true
			providerKeys = append(providerKeys, k)
		}
	}
	if !hasModelsMap {
		return nil, false
	}
	slices.Sort(providerKeys)
	var out []openCatalogEntry
	for _, pk := range providerKeys {
		prov := top[pk]
		provID := strings.ToLower(strings.TrimSpace(prov.ID))
		if provID == "" {
			provID = strings.ToLower(strings.TrimSpace(pk))
		}
		modelKeys := make([]string, 0, len(prov.Models))
		for mk := range prov.Models {
			modelKeys = append(modelKeys, mk)
		}
		slices.Sort(modelKeys)
		for _, mk := range modelKeys {
			item := prov.Models[mk]
			id := strings.TrimSpace(item.ID)
			if id == "" {
				id = strings.TrimSpace(mk)
			}
			if id == "" {
				continue
			}
			entry := openCatalogEntry{
				ID:        id,
				Provider:  provID,
				Tools:     item.ToolCall,
				Reasoning: item.Reasoning,
			}
			if item.Limit != nil {
				entry.ContextWindow = max(0, item.Limit.Context)
			}
			if item.Modalities != nil {
				for _, m := range item.Modalities.Input {
					if strings.EqualFold(strings.TrimSpace(m), "image") {
						entry.Vision = true
						break
					}
				}
			}
			if item.Cost != nil {
				entry.InputPrice = parsePer1MPrice(item.Cost.Input)
				entry.OutputPrice = parsePer1MPrice(item.Cost.Output)
				entry.CacheRead = parsePer1MPrice(item.Cost.CacheRead)
				entry.CacheWrite = parsePer1MPrice(item.Cost.CacheWrite)
			}
			out = append(out, entry)
		}
	}
	return out, true
}

func parseLiteLLMCatalog(raw []byte) ([]openCatalogEntry, bool) {
	var top map[string]struct {
		MaxInputTokens                  int             `json:"max_input_tokens"`
		MaxTokens                       int             `json:"max_tokens"`
		InputCostPerToken               json.RawMessage `json:"input_cost_per_token"`
		OutputCostPerToken              json.RawMessage `json:"output_cost_per_token"`
		CacheReadInputTokenCost         json.RawMessage `json:"cache_read_input_token_cost"`
		CacheCreationInputTokenCost     json.RawMessage `json:"cache_creation_input_token_cost"`
		LiteLLMProvider                 string          `json:"litellm_provider"`
		SupportsFunctionCalling         bool            `json:"supports_function_calling"`
		SupportsParallelFunctionCalling bool            `json:"supports_parallel_function_calling"`
		SupportsVision                  bool            `json:"supports_vision"`
		SupportsReasoning               bool            `json:"supports_reasoning"`
	}
	if err := json.Unmarshal(raw, &top); err != nil || len(top) == 0 {
		return nil, false
	}
	keys := make([]string, 0, len(top))
	recognized := 0
	for k, v := range top {
		if k == "sample_spec" {
			continue
		}
		if strings.TrimSpace(v.LiteLLMProvider) != "" ||
			len(v.InputCostPerToken) > 0 ||
			len(v.OutputCostPerToken) > 0 ||
			v.MaxInputTokens > 0 ||
			v.MaxTokens > 0 {
			recognized++
			keys = append(keys, k)
		}
	}
	if recognized == 0 {
		return nil, false
	}
	slices.Sort(keys)
	out := make([]openCatalogEntry, 0, len(keys))
	for _, k := range keys {
		id := strings.TrimSpace(k)
		if id == "" {
			continue
		}
		item := top[k]
		prov := strings.ToLower(strings.TrimSpace(item.LiteLLMProvider))
		if prov == "" {
			if idx := strings.Index(id, "/"); idx > 0 {
				prov = strings.ToLower(strings.TrimSpace(id[:idx]))
			}
		}
		ctxWindow := item.MaxInputTokens
		if ctxWindow <= 0 {
			ctxWindow = item.MaxTokens
		}
		out = append(out, openCatalogEntry{
			ID:            id,
			Provider:      prov,
			ContextWindow: max(0, ctxWindow),
			Tools:         item.SupportsFunctionCalling || item.SupportsParallelFunctionCalling,
			Vision:        item.SupportsVision,
			Reasoning:     item.SupportsReasoning,
			InputPrice:    parsePerTokenToPer1M(item.InputCostPerToken),
			OutputPrice:   parsePerTokenToPer1M(item.OutputCostPerToken),
			CacheRead:     parsePerTokenToPer1M(item.CacheReadInputTokenCost),
			CacheWrite:    parsePerTokenToPer1M(item.CacheCreationInputTokenCost),
		})
	}
	return out, true
}

func parseJSONFloat(raw json.RawMessage) (float64, bool) {
	s := strings.TrimSpace(string(raw))
	if s == "" || s == "null" {
		return 0, false
	}
	var strVal string
	var f float64
	var err error
	if json.Unmarshal(raw, &strVal) == nil {
		strVal = strings.TrimSpace(strVal)
		if strVal == "" {
			return 0, false
		}
		f, err = strconv.ParseFloat(strVal, 64)
	} else {
		err = json.Unmarshal(raw, &f)
	}
	if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f < 0 {
		return 0, false
	}
	return f, true
}

func parsePer1MPrice(raw json.RawMessage) *float64 {
	f, ok := parseJSONFloat(raw)
	if !ok || f > 1e6 {
		return nil
	}
	rounded := math.Round(f*1e6) / 1e6
	return &rounded
}

func parsePerTokenToPer1M(raw json.RawMessage) *float64 {
	f, ok := parseJSONFloat(raw)
	if !ok {
		return nil
	}
	// OpenRouter & LiteLLM report USD per token (e.g. "0.000003" = $3 / 1M tokens).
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

func stripCatalogDateSuffix(normKey string) string {
	// Strip trailing -YYYYMMDD (8 digits) or -YYYY-MM-DD.
	if len(normKey) > 9 && normKey[len(normKey)-9] == '-' {
		tail := normKey[len(normKey)-8:]
		allDigits := true
		for i := 0; i < len(tail); i++ {
			if tail[i] < '0' || tail[i] > '9' {
				allDigits = false
				break
			}
		}
		if allDigits && (strings.HasPrefix(tail, "202") || strings.HasPrefix(tail, "203")) {
			return normKey[:len(normKey)-9]
		}
	}
	if len(normKey) > 11 && normKey[len(normKey)-11] == '-' && normKey[len(normKey)-6] == '-' && normKey[len(normKey)-3] == '-' {
		y, m, d := normKey[len(normKey)-10:len(normKey)-6], normKey[len(normKey)-5:len(normKey)-3], normKey[len(normKey)-2:]
		if (strings.HasPrefix(y, "202") || strings.HasPrefix(y, "203")) && isDigits(y) && isDigits(m) && isDigits(d) {
			return normKey[:len(normKey)-11]
		}
	}
	return normKey
}

func isDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return len(s) > 0
}

func inferCatalogProviderHints(p model.AIProvider) []string {
	host := ""
	if u, err := url.Parse(strings.TrimSpace(p.BaseURL)); err == nil {
		host = strings.ToLower(u.Hostname())
	}
	name := strings.ToLower(strings.TrimSpace(p.Name))
	switch {
	case strings.Contains(host, "openrouter.ai"):
		return []string{"openrouter"}
	case strings.Contains(host, "deepseek.com") || strings.Contains(name, "deepseek"):
		return []string{"deepseek"}
	case strings.Contains(host, "anthropic.com") || strings.Contains(name, "anthropic"):
		return []string{"anthropic"}
	case strings.Contains(host, "api.openai.com"):
		return []string{"openai"}
	case strings.Contains(host, "generativelanguage.googleapis.com") || strings.Contains(name, "gemini"):
		return []string{"google", "gemini"}
	case strings.Contains(host, "aiplatform.googleapis.com") || strings.Contains(name, "vertex"):
		return []string{"google-vertex", "vertex_ai", "google"}
	case strings.Contains(host, "amazonaws.com") || strings.Contains(name, "bedrock"):
		return []string{"amazon-bedrock", "bedrock"}
	case strings.Contains(host, "bigmodel.cn") || strings.Contains(host, "z.ai") || strings.Contains(name, "zhipu") || strings.Contains(name, "智谱"):
		return []string{"zhipuai", "zhipu", "zai"}
	case strings.Contains(host, "moonshot.cn") || strings.Contains(host, "moonshot.ai") || strings.Contains(name, "kimi") || strings.Contains(name, "moonshot"):
		return []string{"moonshotai", "moonshotai-cn", "moonshot"}
	case strings.Contains(host, "dashscope") || strings.Contains(name, "qwen") || strings.Contains(name, "通义"):
		return []string{"alibaba", "alibaba-cn", "dashscope"}
	case strings.Contains(host, "minimax") || strings.Contains(name, "minimax"):
		return []string{"minimax", "minimax-cn"}
	case strings.Contains(host, "volces.com") || strings.Contains(name, "火山") || strings.Contains(name, "volc"):
		return []string{"volcengine", "doubao"}
	case strings.Contains(host, "x.ai") || strings.Contains(name, "xai"):
		return []string{"xai"}
	case strings.Contains(host, "mistral.ai") || strings.Contains(name, "mistral"):
		return []string{"mistral"}
	case strings.Contains(host, "siliconflow") || strings.Contains(name, "硅基"):
		return []string{"siliconflow"}
	case strings.Contains(host, "githubcopilot") || strings.Contains(name, "copilot"):
		return []string{"github-copilot"}
	}
	switch strings.ToLower(strings.TrimSpace(p.Protocol)) {
	case "anthropic":
		return []string{"anthropic"}
	case "gemini":
		return []string{"google", "gemini"}
	default:
		return nil
	}
}

type catalogLookupIndex struct {
	exact     map[string]openCatalogEntry
	lower     map[string]openCatalogEntry
	norm      map[string]openCatalogEntry
	datedNorm map[string]openCatalogEntry
}

func buildCatalogLookupIndex(entries []openCatalogEntry) catalogLookupIndex {
	idx := catalogLookupIndex{
		exact:     make(map[string]openCatalogEntry, len(entries)),
		lower:     make(map[string]openCatalogEntry, len(entries)),
		norm:      make(map[string]openCatalogEntry, len(entries)),
		datedNorm: make(map[string]openCatalogEntry, len(entries)),
	}
	for _, e := range entries {
		if _, exists := idx.exact[e.ID]; !exists {
			idx.exact[e.ID] = e
		}
		low := strings.ToLower(e.ID)
		if _, exists := idx.lower[low]; !exists {
			idx.lower[low] = e
		}
		nk := normalizeCatalogMatchKey(e.ID)
		if _, exists := idx.norm[nk]; !exists {
			idx.norm[nk] = e
		}
		dk := stripCatalogDateSuffix(nk)
		if dk != "" {
			if _, exists := idx.datedNorm[dk]; !exists {
				idx.datedNorm[dk] = e
			}
		}
	}
	return idx
}

func (idx catalogLookupIndex) match(localID string) (openCatalogEntry, bool) {
	if e, ok := idx.exact[localID]; ok {
		return e, true
	}
	low := strings.ToLower(strings.TrimSpace(localID))
	if e, ok := idx.lower[low]; ok {
		return e, true
	}
	nk := normalizeCatalogMatchKey(localID)
	if e, ok := idx.norm[nk]; ok {
		return e, true
	}
	dk := stripCatalogDateSuffix(nk)
	if e, ok := idx.datedNorm[dk]; ok {
		return e, true
	}
	return openCatalogEntry{}, false
}

func matchOpenCatalogEntry(localID string, preferred *catalogLookupIndex, global catalogLookupIndex) (openCatalogEntry, bool) {
	if preferred != nil {
		if e, ok := preferred.match(localID); ok {
			return e, true
		}
	}
	return global.match(localID)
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

	globalIndex := buildCatalogLookupIndex(entries)
	var preferredIndex *catalogLookupIndex
	if hints := inferCatalogProviderHints(providerCopy); len(hints) > 0 {
		var preferredEntries []openCatalogEntry
		for _, e := range entries {
			if e.Provider != "" && slices.Contains(hints, e.Provider) {
				preferredEntries = append(preferredEntries, e)
			}
		}
		if len(preferredEntries) > 0 {
			idx := buildCatalogLookupIndex(preferredEntries)
			preferredIndex = &idx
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
		remote, matched := matchOpenCatalogEntry(mid, preferredIndex, globalIndex)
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
