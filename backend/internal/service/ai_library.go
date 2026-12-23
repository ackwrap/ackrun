//go:build with_ai

package service

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"sync/atomic"
	"time"
	"unicode"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type aiLibrary struct {
	pools         map[string]*gateway.AccountPool
	quotaCache    []model.AIProviderQuota
	quotaTimer    *time.Timer
	authorization *openRouterFlow
	db            *store.Store
	paths         *paths.Paths
	realtime      atomic.Pointer[RealtimeService]
	ready         bool
}

func (a *AIGateway) Configure(db *store.Store, p *paths.Paths) {
	a.db = db
	a.paths = p
	a.network.db = db
	a.network.initTransport()
}

func (a *AIGateway) workspace() (*model.AIWorkspace, error) {
	if a.db == nil {
		return nil, errors.New("AI store unavailable")
	}
	if !a.ready {
		if err := a.db.InitAI(); err != nil {
			return nil, err
		}
		a.ready = true
	}
	w, err := a.db.AIWorkspace()
	if err == nil {
		// Carry project choices forward without activating old client files.
		upgradeCLISettings(&w.Settings)
		// A legacy editor allowed proxy selections for loopback addresses.
		// Do not carry those dormant overrides over to a later remote URL.
		for i := range w.Providers {
			p := &w.Providers[i]
			if p.NetworkExit.Mode != "" && p.NetworkExit.Mode != "direct" && localAIProvider(p.BaseURL) {
				p.NetworkExit = model.AIExit{}
			}
		}
		a.network.publish(w)
	}
	return w, err
}

func upgradeCLISettings(s *model.AISettings) {
	upgrade := func(client *string) {
		if *client == "gemini" {
			*client = "agy"
		}
	}
	for i := range s.Projects {
		upgrade(&s.Projects[i].Client)
	}
	for i := range s.ClientBindings {
		upgrade(&s.ClientBindings[i].Client)
	}
	for i := range s.Profiles {
		p := &s.Profiles[i]
		for j := range p.Clients {
			upgrade(&p.Clients[j].Client)
		}
		for j := range p.Bindings {
			upgrade(&p.Bindings[j].Client)
		}
	}
}

func (a *AIGateway) recorder() func(model.AIRequest) {
	if a.db == nil {
		return nil
	}
	return func(r model.AIRequest) {
		var alerts []model.AIAlert
		var budget map[string]any
		err := a.db.RecordAIWithAlerts(r, 0, func(n *store.AINotices, b model.AIBudget, s model.AISettings) {
			var crossed bool
			alerts, crossed = requestAlerts(n, b, s, r, time.Now())
			if crossed {
				budget = map[string]any{"daily_spent_usd": b.Day, "monthly_spent_usd": b.Month, "daily_budget_usd": s.DailyBudgetUSD, "monthly_budget_usd": s.MonthlyBudgetUSD, "exceeded": true}
			}
		})
		if err != nil {
			logging.Error("ai.usage.write", "Cannot save request metadata")
			return
		}
		a.emit("ai.request", r)
		if budget != nil {
			a.emit("ai.budget", budget)
		}
		a.emitAlerts(alerts)
	}
}

func (a *AIGateway) History(days int, filters ...model.AIHistoryFilter) (model.AIHistory, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed || a.db == nil {
		return model.AIHistory{}, "AI_UNAVAILABLE"
	}
	if !a.ready {
		if _, err := a.workspace(); err != nil {
			return model.AIHistory{}, "AI_STORE"
		}
	}
	h, err := a.db.AIHistory(days, filters...)
	if err != nil {
		return h, "AI_STORE"
	}
	if h.Sessions != nil {
		w, err := a.workspace()
		if err != nil {
			return model.AIHistory{}, "AI_STORE"
		}
		projects := make(map[string]model.AIProject, len(w.Settings.Projects))
		for _, p := range w.Settings.Projects {
			projects[p.ID] = p
		}
		for i := range h.Sessions.Items {
			item := &h.Sessions.Items[i]
			item.CanResume = gateway.CanResumeConversation(projects[item.Latest.ProjectID], item.Latest)
			item.Latest.ResumeID = ""
		}
	}
	return h, ""
}

func aiProvider(w *model.AIWorkspace, id string) *model.AIProvider {
	for i := range w.Providers {
		if w.Providers[i].ID == id {
			return &w.Providers[i]
		}
	}
	return nil
}

func aiName(v string, n int) bool {
	return v != "" && len(v) <= n && strings.IndexFunc(v, unicode.IsControl) < 0
}

func (a *AIGateway) cipherForAI(w *model.AIWorkspace) (*secretCipher, error) {
	create := !slices.ContainsFunc(w.Providers, func(p model.AIProvider) bool { return p.HasKey })
	if create {
		// The same key also protects library definitions. Never replace it
		// while there is still encrypted data, even without provider keys.
		hasResources, err := a.db.HasAIResources()
		if err != nil {
			return nil, err
		}
		create = !hasResources && !a.db.HasAIUndo()
	}
	return loadOrCreateSecretCipher(a.paths.AISecretKeyPath(), create, errors.New("AI credential key unavailable"))
}

func (a *AIGateway) Edit(edit model.AIEdit) string {
	_, code := a.EditWithResult(edit)
	return code
}

func (a *AIGateway) syncGatewayRuntimeLocked() {
	if a.active == nil {
		return
	}
	w, err := a.workspace()
	if err != nil || w == nil {
		return
	}
	a.active.SetGatewayKeys(w.Settings.GatewayKeys)
	plans := make(map[string]*gateway.Plan, len(w.Settings.ClientBindings))
	for _, b := range w.Settings.ClientBindings {
		if !b.Enabled || strings.TrimSpace(b.Client) == "" || strings.TrimSpace(b.Source) == "" {
			continue
		}
		if p, code := a.resolve(model.AIStart{Source: b.Source, Model: b.Model}); code == "" {
			cp := p
			plans[b.Client] = &cp
		}
	}
	a.active.SetClientPlans(plans)
	a.syncProjectPlans(w)
	condItems := make([]struct {
		Rule model.AIConditionRule
		Plan *gateway.Plan
	}, 0, len(w.Settings.ConditionRules))
	for _, r := range w.Settings.ConditionRules {
		if !r.Enabled || strings.TrimSpace(r.TargetSource) == "" {
			continue
		}
		if p, code := a.resolve(model.AIStart{Source: r.TargetSource, Model: r.TargetModel}); code == "" {
			cp := p
			condItems = append(condItems, struct {
				Rule model.AIConditionRule
				Plan *gateway.Plan
			}{Rule: r, Plan: &cp})
		}
	}
	a.active.SetConditionPlans(condItems)
	a.active.SetPrivacyConfig(w.Settings.Privacy)
	if len(a.quotaCache) > 0 {
		a.active.SetQuotaSnapshots(a.quotaCache)
	}
	intentTargets := make(map[string]*gateway.Plan, len(w.Settings.Intent.IntentTargets))
	for intent, src := range w.Settings.Intent.IntentTargets {
		if strings.TrimSpace(src) == "" {
			continue
		}
		if p, code := a.resolve(model.AIStart{Source: src}); code == "" {
			cp := p
			intentTargets[intent] = &cp
		}
	}
	var classifierPlan *gateway.Plan
	if w.Settings.Intent.Enabled && strings.EqualFold(w.Settings.Intent.Mode, "llm") && w.Settings.Intent.ClassifierSource != "" {
		if p, code := a.resolve(model.AIStart{Source: w.Settings.Intent.ClassifierSource, Model: w.Settings.Intent.ClassifierModel}); code == "" {
			cp := p
			classifierPlan = &cp
		}
	}
	a.active.SetIntentConfig(w.Settings.Intent, intentTargets, classifierPlan)
}

func validatePrivacy(pv model.AIPrivacyConfig) bool {
	if pv.Action != "" && pv.Action != "redact" && pv.Action != "mask_restore" && pv.Action != "block" {
		return false
	}
	if len(pv.CustomRules) > 32 {
		return false
	}
	for i := range pv.CustomRules {
		r := &pv.CustomRules[i]
		r.Name = strings.TrimSpace(r.Name)
		r.Pattern = strings.TrimSpace(r.Pattern)
		if r.ID == "" {
			r.ID = "priv-" + rand.Text()
		}
		if !aiName(r.Name, 96) || r.Pattern == "" || len(r.Pattern) > 256 {
			return false
		}
		if re, err := regexp.Compile(r.Pattern); err != nil || re.MatchString("") {
			return false
		}
	}

	return true
}

var supportedAIClients = []string{"codex", "claude", "agy", "opencode", "claude-desktop", "cursor", "copilot"}

func validClientSnapshots(items []model.AIClientSnapshot) bool {
	seen := map[string]bool{}
	for _, c := range items {
		if !slices.Contains(supportedAIClients, c.Client) || seen[c.Client] || len(c.SlotModels) > 3 || len(c.ReasoningEffort) > 32 || len(c.Model) > 256 {
			return false
		}
		seen[c.Client] = true
		for k, v := range c.SlotModels {
			if !slices.Contains([]string{"opus", "sonnet", "haiku"}, k) || len(v) > 256 {
				return false
			}
		}
	}
	return true
}

func (a *AIGateway) bindingPlans(items []model.AIClientBinding) (map[string]*gateway.Plan, string) {
	plans := make(map[string]*gateway.Plan)
	for _, b := range items {
		if !b.Enabled {
			continue
		}
		if !slices.Contains(supportedAIClients, b.Client) || plans[b.Client] != nil {
			return nil, "AI_INVALID"
		}
		p, code := a.resolve(model.AIStart{Source: b.Source, Model: b.Model})
		if code != "" {
			return nil, code
		}
		if a.active != nil && !a.active.AcceptsPlan(p, false) {
			return nil, "AI_INVALID"
		}
		plans[b.Client] = &p
	}
	return plans, ""
}

func (a *AIGateway) Preview(edit model.AIEdit) (map[string]any, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return nil, "AI_UNAVAILABLE"
	}
	switch edit.Action {
	case "network_options":
		return a.network.options(), ""
	case "resource_list", "resource_read", "resource_skill_import":
		return a.previewResource(edit)
	case "project_launch_preview":
		return a.previewProject(edit.Project, edit.ResumeSession)
	case "privacy_preview":
		if !validatePrivacy(edit.Privacy) || len(edit.Sample) > 8192 {
			return nil, "AI_INVALID"
		}
		return gateway.PreviewPrivacy(edit.Privacy, edit.Sample), ""
	case "auto_group_preview":
		w, err := a.workspace()
		if err != nil {
			return nil, "AI_STORE"
		}
		return map[string]any{"groups": buildAutoGroupSuggestions(w)}, ""
	case "route_simulate":
		w, err := a.workspace()
		if err != nil {
			return nil, "AI_STORE"
		}
		var req model.AIRouteSimulationRequest
		if edit.Simulation != nil {
			req = *edit.Simulation
		}
		if req.ContextChars < 0 || req.ContextChars > 10_000_000 || len(req.SampleText) > 8192 || len(req.Project) > 128 || len(req.SessionID) > 256 {
			return nil, "AI_INVALID"
		}
		now := time.Now()
		if req.TimeHM != "" {
			t, e := time.ParseInLocation("15:04", req.TimeHM, time.Local)
			if e != nil {
				return nil, "AI_INVALID"
			}
			now = time.Date(now.Year(), now.Month(), now.Day(), t.Hour(), t.Minute(), 0, 0, time.Local)
		}
		if req.HasWeekday {
			if req.Weekday < 0 || req.Weekday > 6 {
				return nil, "AI_INVALID"
			}
			delta := req.Weekday - int(now.Weekday())
			now = now.AddDate(0, 0, delta)
		}
		sourceID := strings.TrimSpace(req.Source)
		sourceModel := strings.TrimSpace(req.Model)
		// An explicit simulation source is an override. Otherwise use the
		// client binding before falling back to the gateway default.
		if sourceID == "" && req.Client != "" {
			for _, binding := range w.Settings.ClientBindings {
				if binding.Enabled && binding.Client == req.Client {
					sourceID, sourceModel = binding.Source, binding.Model
					break
				}
			}
		}
		if sourceID == "" && a.active != nil {
			st := a.active.Status()
			sourceID = st.Source
			sourceModel = st.Model
		}
		if sourceID == "" && len(w.Routes) > 0 {
			sourceID = w.Routes[0].ID
		}
		if sourceID == "" {
			for _, p := range w.Providers {
				if p.Enabled {
					sourceID = p.ID
					break
				}
			}
		}
		var defaultPlan *gateway.Plan
		if sourceID != "" {
			p, code := a.resolve(model.AIStart{Source: sourceID, Model: sourceModel})
			if code != "" {
				return nil, code
			}
			defaultPlan = &p
		}
		condItems := make([]struct {
			Rule model.AIConditionRule
			Plan *gateway.Plan
		}, 0, len(w.Settings.ConditionRules))
		for _, rule := range w.Settings.ConditionRules {
			if !rule.Enabled || strings.TrimSpace(rule.TargetSource) == "" {
				continue
			}
			if p, code := a.resolve(model.AIStart{Source: rule.TargetSource, Model: rule.TargetModel}); code == "" {
				cp := p
				condItems = append(condItems, struct {
					Rule model.AIConditionRule
					Plan *gateway.Plan
				}{Rule: rule, Plan: &cp})
			}
		}
		intentTargets := make(map[string]*gateway.Plan, len(w.Settings.Intent.IntentTargets))
		for intent, src := range w.Settings.Intent.IntentTargets {
			if strings.TrimSpace(src) == "" {
				continue
			}
			if p, code := a.resolve(model.AIStart{Source: src}); code == "" {
				cp := p
				intentTargets[intent] = &cp
			}
		}
		simServer := a.active
		if simServer == nil {
			simServer = &gateway.Server{}
			if len(a.quotaCache) > 0 {
				simServer.SetQuotaSnapshots(a.quotaCache)
			}
		}
		simRes := simServer.SimulatePlan(defaultPlan, condItems, w.Settings.Intent, intentTargets, req, now)
		return map[string]any{"simulation": simRes}, ""
	case "condition_preview":
		w, err := a.workspace()
		if err != nil {
			return nil, "AI_STORE"
		}
		in := edit.ConditionRule
		now := time.Now()
		if in.TimeWindow != "" {
			t, e := time.ParseInLocation("15:04", in.TimeWindow, time.Local)
			if e != nil {
				return nil, "AI_INVALID"
			}
			now = time.Date(now.Year(), now.Month(), now.Day(), t.Hour(), t.Minute(), 0, 0, time.Local)
		}
		if len(in.Weekdays) > 0 {
			if !gateway.ValidWeekdays(in.Weekdays) {
				return nil, "AI_INVALID"
			}
			delta := in.Weekdays[0] - int(now.Weekday())
			now = now.AddDate(0, 0, delta)
		}
		if in.MinContextChars < 0 || !gateway.ValidIntentName(in.Intent) {
			return nil, "AI_INVALID"
		}
		condIn := gateway.ConditionInput{
			Client:       in.Client,
			HasImage:     in.HasImage,
			HasReasoning: in.HasReasoning,
			IsCompact:    in.IsCompact,
			ContextChars: in.MinContextChars,
			Project:      in.Project,
			Intent:       in.Intent,
			Now:          now,
		}
		for _, rule := range w.Settings.ConditionRules {
			if gateway.MatchesConditionContext(rule, condIn) {
				if _, code := a.resolve(model.AIStart{Source: rule.TargetSource, Model: rule.TargetModel}); code != "" {
					return nil, code
				}
				return map[string]any{"match": rule}, ""
			}
		}
		return map[string]any{"match": nil}, ""
	}
	return nil, "AI_INVALID"
}

func (a *AIGateway) EditWithResult(edit model.AIEdit) (string, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return "", "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		return "", "AI_STORE"
	}
	if edit.Instance != "" && (a.active == nil || a.active.Status().Instance != edit.Instance) {
		return "", "AI_CHANGED"
	}
	id := edit.ID
	if edit.Action == "provider" {
		id = edit.Provider.ID
	}
	if edit.Action == "route" {
		id = edit.Route.ID
	}
	switch edit.Action {
	case "resource_save", "resource_remove", "resource_assign":
		return "", a.editResource(w, edit)
	case "project_save", "project_remove", "project_launched":
		return "", a.editProject(w, edit)
	case "account_import":
		return "", a.importLocalAccount(w, edit)
	case "account_save", "account_delete", "account_prefer":
		kind := strings.ToLower(strings.TrimSpace(edit.Account.Kind))
		if kind == "" {
			kind = gateway.AccountKindAPIKey
		}
		if edit.Action == "account_save" && (edit.Account.ID == "" || edit.APIKey != "") && !gateway.ValidUserAccountKind(kind) {
			return "", "AI_INVALID"
		}
		return "", a.editAccount(w, edit, kind)
	case "model_preferences":
		s := w.Settings
		if len(edit.Settings.Favorites) > 4096 || len(edit.Settings.RecentModels) > 12 {
			return "", "AI_INVALID"
		}
		for _, set := range [][]string{edit.Settings.Favorites, edit.Settings.RecentModels} {
			for _, key := range set {
				if !aiName(key, 512) {
					return "", "AI_INVALID"
				}
			}
		}
		s.Favorites = edit.Settings.Favorites
		s.RecentModels = edit.Settings.RecentModels
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.emit("ai.gateway", map[string]any{"action": "model_preferences"})
		return "", ""
	case "network_exit":
		return "", a.saveNetworkExit(w, edit)
	case "alert_settings":
		v := edit.Settings.Alerts
		if v.Failures < 0 || v.Failures > 100 {
			return "", "AI_INVALID"
		}
		if v != w.Settings.Alerts {
			old := w.Settings.Alerts
			w.Settings.Alerts = v
			if a.db.SaveAIAlerts(w.Settings, old) != nil {
				return "", "AI_STORE"
			}
			a.scheduleQuotaLocked(w)
			a.emit("ai.gateway", map[string]any{"action": edit.Action})
			logging.Info("ai.alert.settings", "Updated AI reminders")
		}
		return "", ""
	case "settings":
		s := w.Settings
		s.RetentionDays = edit.Settings.RetentionDays
		s.DailyBudgetUSD = edit.Settings.DailyBudgetUSD
		s.MonthlyBudgetUSD = edit.Settings.MonthlyBudgetUSD
		if s.RetentionDays < 1 || s.RetentionDays > 365 || s.DailyBudgetUSD < 0 || s.MonthlyBudgetUSD < 0 || s.DailyBudgetUSD > 1e6 || s.MonthlyBudgetUSD > 1e6 {
			return "", "AI_INVALID"
		}
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		logging.Info("ai.settings.save", "AI workspace settings updated")
		a.emit("ai.budget", map[string]any{
			"retention_days":     s.RetentionDays,
			"daily_budget_usd":   s.DailyBudgetUSD,
			"monthly_budget_usd": s.MonthlyBudgetUSD,
		})
		return "", ""
	case "client_binding":
		b := edit.ClientBinding
		b.Client = strings.ToLower(strings.TrimSpace(b.Client))
		b.Source = strings.TrimSpace(b.Source)
		b.Model = strings.TrimSpace(b.Model)
		b.ReasoningEffort = strings.ToLower(strings.TrimSpace(b.ReasoningEffort))
		if !slices.Contains(supportedAIClients, b.Client) {
			return "", "AI_INVALID"
		}
		if b.Source != "" && !aiName(b.Source, 128) {
			return "", "AI_INVALID"
		}
		if b.Model != "" && !aiName(b.Model, 256) {
			return "", "AI_INVALID"
		}
		s := w.Settings
		replaced := false
		for i := range s.ClientBindings {
			if s.ClientBindings[i].Client == b.Client {
				s.ClientBindings[i] = b
				replaced = true
				break
			}
		}
		if !replaced {
			s.ClientBindings = append(s.ClientBindings, b)
		}
		plans, code := a.bindingPlans(s.ClientBindings)
		if code != "" {
			return "", code
		}
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		if a.active != nil {
			a.active.SetClientPlans(plans)
		}
		logging.Info("ai.client.binding", "Updated client binding for %s", b.Client)
		a.emit("ai.gateway", map[string]any{"action": "client_binding", "client": b.Client})
		return "", ""
	case "profile_save":
		prof := edit.Profile
		prof.Name = strings.TrimSpace(prof.Name)
		prof.Description = strings.TrimSpace(prof.Description)
		if !aiName(prof.Name, 96) || len(prof.Description) > 256 {
			return "", "AI_INVALID"
		}
		if prof.ID == "" {
			prof.ID = "prof-" + rand.Text()
		}
		prof.UpdatedAt = time.Now().UnixMilli()
		s := w.Settings
		if len(prof.Bindings) == 0 && len(s.ClientBindings) > 0 {
			prof.Bindings = slices.Clone(s.ClientBindings)
		}
		if prof.DefaultSource == "" && a.active != nil {
			st := a.active.Status()
			prof.DefaultSource = st.Source
			prof.DefaultModel = st.Model
		}
		if !validClientSnapshots(prof.Clients) {
			return "", "AI_INVALID"
		}
		if prof.DefaultSource != "" {
			if _, code := a.resolve(model.AIStart{Source: prof.DefaultSource, Model: prof.DefaultModel}); code != "" {
				return "", code
			}
		}
		if _, code := a.bindingPlans(prof.Bindings); code != "" {
			return "", code
		}
		replaced := false
		for i := range s.Profiles {
			if s.Profiles[i].ID == prof.ID {
				s.Profiles[i] = prof
				replaced = true
				break
			}
		}
		if !replaced {
			if len(s.Profiles) >= 32 {
				return "", "AI_INVALID"
			}
			s.Profiles = append(s.Profiles, prof)
		}
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		logging.Info("ai.profile.save", "Saved AI configuration profile")
		a.emit("ai.gateway", map[string]any{"action": "profile_save", "id": prof.ID})
		return "", ""
	case "profile_delete":
		s := w.Settings
		s.Profiles = slices.DeleteFunc(s.Profiles, func(p model.AIConfigProfile) bool { return p.ID == id })
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		logging.Info("ai.profile.delete", "Deleted AI configuration profile")
		a.emit("ai.gateway", map[string]any{"action": "profile_delete", "id": id})
		return "", ""
	case "profile_apply":
		if edit.SwitchRevision != "" && (a.active == nil || switchRevision(a.active.Status(), w) != edit.SwitchRevision) {
			return "", "AI_CHANGED"
		}
		s := w.Settings
		var target *model.AIConfigProfile
		for i := range s.Profiles {
			if s.Profiles[i].ID == id {
				target = &s.Profiles[i]
				break
			}
		}
		if target == nil {
			return "", "AI_CHANGED"
		}
		if edit.UpdatedAt != 0 && edit.UpdatedAt != target.UpdatedAt {
			return "", "AI_CHANGED"
		}
		if !validClientSnapshots(target.Clients) {
			return "", "AI_INVALID"
		}
		plans, code := a.bindingPlans(target.Bindings)
		if code != "" {
			return "", code
		}
		var next gateway.Plan
		if target.DefaultSource != "" {
			if a.active == nil {
				return "", "AI_STOPPED"
			}
			next, code = a.resolve(model.AIStart{Source: target.DefaultSource, Model: target.DefaultModel})
			if code != "" {
				return "", code
			}
			if !hasAvailableAccount(next) {
				return "", "AI_ACCOUNT_UNAVAILABLE"
			}
			if !a.active.AcceptsPlan(next, true) {
				return "", "AI_PROTOCOL"
			}
		}
		s.ClientBindings = slices.Clone(target.Bindings)
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		if a.active != nil {
			// The service lock protects the same instance and protocol checked above.
			if target.DefaultSource != "" && !a.active.Switch(next) {
				if a.db.SaveAISettings(w.Settings) != nil {
					return "", "AI_STORE"
				}
				return "", "AI_PROTOCOL"
			}
			a.active.SetClientPlans(plans)
		}
		logging.Info("ai.profile.apply", "Applied AI configuration profile")
		a.emit("ai.gateway", map[string]any{"action": "profile_apply", "id": target.ID})
		return "", ""
	case "gateway_key_create":
		k := edit.GatewayKey
		k.Name = strings.TrimSpace(k.Name)
		if !aiName(k.Name, 96) || k.DailyLimitUSD < 0 || k.DailyLimitUSD > 1e6 || k.DailyReqLimit < 0 || k.DailyReqLimit > 1_000_000 {
			return "", "AI_INVALID"
		}
		s := w.Settings
		if len(s.GatewayKeys) >= 32 {
			return "", "AI_INVALID"
		}
		var rawBytes [24]byte
		rand.Read(rawBytes[:])
		plain := "ak_gw_" + base64.RawURLEncoding.EncodeToString(rawBytes[:])
		k.ID = "key-" + rand.Text()
		k.Prefix = plain[:12] + "…"
		k.KeyHash = gateway.HashGatewayKey(plain)
		k.Enabled = true
		k.CreatedAt = time.Now().UnixMilli()
		k.TodayCost, k.TodayRequests, k.LastUsedAt = 0, 0, 0
		s.GatewayKeys = append(s.GatewayKeys, k)
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.key.create", "Created named AI gateway access key")
		a.emit("ai.gateway", map[string]any{"action": "gateway_key_create", "id": k.ID})
		return plain, ""
	case "gateway_key_rotate":
		s := w.Settings
		for i, k := range s.GatewayKeys {
			if k.ID != id {
				continue
			}
			var raw [24]byte
			rand.Read(raw[:])
			plain := "ak_gw_" + base64.RawURLEncoding.EncodeToString(raw[:])
			s.GatewayKeys[i].Prefix = plain[:12] + "…"
			s.GatewayKeys[i].KeyHash = gateway.HashGatewayKey(plain)
			if a.db.SaveAISettings(s) != nil {
				return "", "AI_STORE"
			}
			if a.active != nil {
				a.active.SetGatewayKeys(s.GatewayKeys)
			}
			logging.Info("ai.key.rotate", "Rotated named AI gateway access key")
			a.emit("ai.gateway", map[string]any{"action": edit.Action, "id": id})
			return plain, ""
		}
		return "", "AI_CHANGED"
	case "gateway_key_update":
		k := edit.GatewayKey
		k.Name = strings.TrimSpace(k.Name)
		if k.ID == "" || !aiName(k.Name, 96) || k.DailyLimitUSD < 0 || k.DailyLimitUSD > 1e6 || k.DailyReqLimit < 0 || k.DailyReqLimit > 1_000_000 {
			return "", "AI_INVALID"
		}
		s := w.Settings
		found := false
		for i := range s.GatewayKeys {
			if s.GatewayKeys[i].ID == k.ID {
				s.GatewayKeys[i].Name = k.Name
				s.GatewayKeys[i].AllowedClients = k.AllowedClients
				s.GatewayKeys[i].AllowedModels = k.AllowedModels
				s.GatewayKeys[i].DailyLimitUSD = k.DailyLimitUSD
				s.GatewayKeys[i].DailyReqLimit = k.DailyReqLimit
				s.GatewayKeys[i].Enabled = k.Enabled
				found = true
				break
			}
		}
		if !found {
			return "", "AI_CHANGED"
		}
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.key.update", "Updated named AI gateway access key")
		a.emit("ai.gateway", map[string]any{"action": "gateway_key_update", "id": k.ID})
		return "", ""
	case "gateway_key_delete":
		s := w.Settings
		s.GatewayKeys = slices.DeleteFunc(s.GatewayKeys, func(k model.AIGatewayKey) bool { return k.ID == id })
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.key.delete", "Revoked named AI gateway access key")
		a.emit("ai.gateway", map[string]any{"action": "gateway_key_delete", "id": id})
		return "", ""
	case "route_seat_pause":
		if a.active == nil {
			return "", "AI_STOPPED"
		}
		if strings.TrimSpace(id) == "" {
			return "", "AI_INVALID"
		}
		a.active.SetSeatPaused(strings.TrimSpace(id), edit.Paused)
		logging.Info("ai.route.seat", "Updated route member pause state (%s paused=%t)", id, edit.Paused)
		return "", ""
	case "condition_rule_move":
		s := w.Settings
		pos := slices.IndexFunc(s.ConditionRules, func(rule model.AIConditionRule) bool { return rule.ID == id })
		if pos < 0 || edit.Position < 0 || edit.Position >= len(s.ConditionRules) {
			return "", "AI_CHANGED"
		}
		rule := s.ConditionRules[pos]
		s.ConditionRules = slices.Insert(slices.Delete(s.ConditionRules, pos, pos+1), edit.Position, rule)
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		a.emit("ai.route", map[string]any{"action": edit.Action, "id": id})
		return "", ""
	case "condition_rule_save":
		cr := edit.ConditionRule
		cr.Name = strings.TrimSpace(cr.Name)
		cr.Client = strings.ToLower(strings.TrimSpace(cr.Client))
		cr.TargetSource = strings.TrimSpace(cr.TargetSource)
		cr.TargetModel = strings.TrimSpace(cr.TargetModel)
		cr.TimeWindow = strings.TrimSpace(cr.TimeWindow)
		cr.Project = strings.TrimSpace(cr.Project)
		cr.Intent = strings.ToLower(strings.TrimSpace(cr.Intent))
		if !aiName(cr.Name, 96) || cr.TargetSource == "" || cr.MinContextChars < 0 || cr.MinContextChars > 10_000_000 {
			return "", "AI_INVALID"
		}
		if !gateway.ValidTimeWindow(cr.TimeWindow) || !gateway.ValidWeekdays(cr.Weekdays) || !gateway.ValidIntentName(cr.Intent) {
			return "", "AI_INVALID"
		}
		if cr.Project != "" && !aiName(cr.Project, 128) {
			return "", "AI_INVALID"
		}
		cr.Weekdays = gateway.NormalizeWeekdays(cr.Weekdays)
		if cr.Enabled {
			p, code := a.resolve(model.AIStart{Source: cr.TargetSource, Model: cr.TargetModel})
			if code != "" {
				return "", code
			}
			if a.active != nil && !a.active.AcceptsPlan(p, false) {
				return "", "AI_INVALID"
			}
		}
		if cr.ID == "" {
			cr.ID = "cond-" + rand.Text()
		} else if !slices.ContainsFunc(w.Settings.ConditionRules, func(rule model.AIConditionRule) bool { return rule.ID == cr.ID }) {
			return "", "AI_CHANGED"
		}
		s := w.Settings
		replaced := false
		for i := range s.ConditionRules {
			if s.ConditionRules[i].ID == cr.ID {
				s.ConditionRules[i] = cr
				replaced = true
				break
			}
		}
		if !replaced {
			if len(s.ConditionRules) >= 32 {
				return "", "AI_INVALID"
			}
			s.ConditionRules = append(s.ConditionRules, cr)
		}
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.route.condition", "Saved conditional routing rule")
		a.emit("ai.route", map[string]any{"action": "condition_rule_save", "id": cr.ID})
		return "", ""
	case "intent_settings":
		ic := edit.Intent
		ic.Mode = strings.ToLower(strings.TrimSpace(ic.Mode))
		if ic.Mode == "" {
			ic.Mode = "heuristic"
		}
		if ic.Mode != "heuristic" && ic.Mode != "llm" {
			return "", "AI_INVALID"
		}
		if ic.TimeoutMs < 0 || ic.TimeoutMs > 10000 {
			return "", "AI_INVALID"
		}
		ic.ClassifierSource = strings.TrimSpace(ic.ClassifierSource)
		ic.ClassifierModel = strings.TrimSpace(ic.ClassifierModel)
		if ic.Enabled && ic.Mode == "llm" {
			if ic.ClassifierSource == "" || ic.ClassifierModel == "" {
				return "", "AI_INVALID"
			}
			if p, code := a.resolve(model.AIStart{Source: ic.ClassifierSource, Model: ic.ClassifierModel}); code != "" {
				return "", code
			} else if a.active != nil && !a.active.AcceptsPlan(p, false) {
				return "", "AI_INVALID"
			}
		}
		cleanTargets := make(map[string]string, len(ic.IntentTargets))
		for k, v := range ic.IntentTargets {
			k = strings.ToLower(strings.TrimSpace(k))
			v = strings.TrimSpace(v)
			if v == "" {
				continue
			}
			if !gateway.ValidIntentName(k) || !aiName(v, 128) {
				return "", "AI_INVALID"
			}
			if ic.Enabled {
				p, code := a.resolve(model.AIStart{Source: v})
				if code != "" {
					return "", code
				}
				if a.active != nil && !a.active.AcceptsPlan(p, false) {
					return "", "AI_INVALID"
				}
			}
			cleanTargets[k] = v
		}
		ic.IntentTargets = cleanTargets
		s := w.Settings
		s.Intent = ic
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.route.intent", "Updated intent routing settings (enabled=%t mode=%s)", ic.Enabled, ic.Mode)
		a.emit("ai.route", map[string]any{"action": "intent_settings", "enabled": ic.Enabled})
		return "", ""
	case "route_auto_group":
		strategy := strings.TrimSpace(edit.Route.Strategy)
		if strategy == "" {
			strategy = "priority"
		}
		if !validRouteStrategy(strategy) {
			return "", "AI_ROUTE"
		}
		suggestions := buildAutoGroupSuggestions(w)
		wantKey := strings.ToLower(strings.TrimSpace(edit.Model))
		var pending []model.AIRoute
		for _, sg := range suggestions {
			if sg.Exists {
				continue
			}
			if wantKey != "" && strings.ToLower(sg.Key) != wantKey {
				continue
			}
			name := uniqueRouteName(w.Routes, sg.SuggestedName)
			r := model.AIRoute{
				ID:       "r-" + rand.Text(),
				Name:     name,
				Strategy: strategy,
				Members:  sg.Members,
			}
			if code := validateRoute(w, r, ""); code != "" {
				return "", code
			}
			pending = append(pending, r)
			w.Routes = append(w.Routes, r)
		}
		created := len(pending)
		if created > 0 && a.db.CreateAIRoutes(pending) != nil {
			return "", "AI_STORE"
		}
		if created == 0 && wantKey != "" {
			return "", "AI_CHANGED"
		}
		logging.Info("ai.route.autogroup", "Auto-generated %d routing group(s)", created)
		a.emit("ai.route", map[string]any{"action": "route_auto_group", "created": created})
		return "", ""
	case "condition_rule_delete":
		s := w.Settings
		s.ConditionRules = slices.DeleteFunc(s.ConditionRules, func(r model.AIConditionRule) bool { return r.ID == id })
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.route.condition", "Deleted conditional routing rule")
		a.emit("ai.route", map[string]any{"action": "condition_rule_delete", "id": id})
		return "", ""
	case "privacy_settings":
		pv := edit.Privacy
		if !validatePrivacy(pv) {
			return "", "AI_INVALID"
		}
		s := w.Settings
		s.Privacy = pv
		if a.db.SaveAISettings(s) != nil {
			return "", "AI_STORE"
		}
		a.syncGatewayRuntimeLocked()
		logging.Info("ai.privacy.save", "Updated AI privacy protection settings")
		a.emit("ai.gateway", map[string]any{"action": "privacy_settings"})
		return "", ""
	case "catalog_sync_apply":
		return "", a.applyCatalogSyncLocked(w, edit)
	case "warmup_settings":
		return "", a.saveWarmupSettingsLocked(w, edit)
	}
	if edit.Action == "model_spec" {
		p := aiProvider(w, id)
		sp := edit.ModelSpec
		sp.ID = strings.TrimSpace(sp.ID)
		sp.APIFormat = strings.ToLower(strings.TrimSpace(sp.APIFormat))
		if !validModelAPIFormat(sp.APIFormat) {
			return "", "AI_INVALID"
		}
		if sp.Disabled {
			for _, project := range w.Settings.Projects {
				if project.Source == id && project.Model == sp.ID {
					return "", "AI_REFERENCED"
				}
			}
		}
		if sp.Disabled && a.active != nil && a.active.Uses(id) {
			st := a.active.Status()
			if st.Source == id && st.Model == sp.ID {
				return "", "AI_IN_USE"
			}
			for _, b := range w.Settings.ClientBindings {
				if b.Enabled && b.Source == id && b.Model == sp.ID {
					return "", "AI_IN_USE"
				}
			}
			for _, rule := range w.Settings.ConditionRules {
				if rule.Enabled && rule.TargetSource == id && rule.TargetModel == sp.ID {
					return "", "AI_IN_USE"
				}
			}
		}
		sp.Alias = strings.TrimSpace(sp.Alias)
		if !validPriceFields(sp.PriceFields) {
			return "", "AI_INVALID"
		}
		sp.PriceUpdatedAt = time.Now().UnixMilli()
		if p == nil || !aiName(sp.ID, 256) || (sp.Alias != "" && !aiName(sp.Alias, 256)) ||
			sp.ContextWindow < 0 || sp.ContextWindow > 100_000_000 ||
			sp.InputPrice < 0 || sp.OutputPrice < 0 || sp.CacheReadPrice < 0 || sp.CacheWritePrice < 0 ||
			sp.InputPrice > 1e6 || sp.OutputPrice > 1e6 || sp.CacheReadPrice > 1e6 || sp.CacheWritePrice > 1e6 {
			return "", "AI_INVALID"
		}
		if !slices.Contains(p.Models, sp.ID) {
			if len(p.Models) >= 128 {
				return "", "AI_MODEL_LIMIT"
			}
			p.Models = append(p.Models, sp.ID)
		}
		replaced := false
		for i := range p.ModelCatalog {
			if p.ModelCatalog[i].ID == sp.ID {
				if sameSpecRates(p.ModelCatalog[i], sp) {
					sp.PriceUpdatedAt = p.ModelCatalog[i].PriceUpdatedAt
				}
				p.ModelCatalog[i] = sp
				replaced = true
				break
			}
		}
		if !replaced {
			p.ModelCatalog = append(p.ModelCatalog, sp)
		}
		if a.db.SaveAIProvider(*p, nil, nil) != nil {
			return "", "AI_STORE"
		}
		// Immediately refresh active gateway plan so model disable/alias/price takes effect live.
		if a.active != nil && a.active.Uses(id) {
			st := a.active.Status()
			if plan, code := a.resolve(model.AIStart{Source: st.Source, Model: st.Model}); code == "" {
				a.active.RefreshPlan(plan)
			}
			a.syncGatewayRuntimeLocked()
		}
		logging.Info("ai.model.spec", "Updated model metadata")
		a.emit("ai.provider", map[string]any{"action": "model_spec", "id": id, "model": sp.ID, "disabled": sp.Disabled})
		return "", ""
	}
	if edit.Action == "save_model" {
		p := aiProvider(w, id)
		if p == nil || !aiName(edit.Model, 256) {
			return "", "AI_INVALID"
		}
		if slices.Contains(p.Models, edit.Model) {
			return "", ""
		}
		if len(p.Models) >= 128 {
			return "", "AI_MODEL_LIMIT"
		}
		p.Models = append(p.Models, edit.Model)
		if a.db.SaveAIProvider(*p, nil, nil) != nil {
			return "", "AI_STORE"
		}
		logging.Info("ai.model.save", "Added model to provider")
		return "", ""
	}
	if id != "" && a.active != nil && a.active.Uses(id) {
		return "", "AI_IN_USE"
	}
	if id != "" && (edit.Action == "delete_provider" || edit.Action == "delete_route" || edit.Action == "provider" && !edit.Provider.Enabled) {
		for _, project := range w.Settings.Projects {
			if project.Source == id {
				return "", "AI_REFERENCED"
			}
		}
		for _, b := range w.Settings.ClientBindings {
			if b.Enabled && b.Source == id {
				return "", "AI_REFERENCED"
			}
		}
		for _, cr := range w.Settings.ConditionRules {
			if cr.Enabled && cr.TargetSource == id {
				return "", "AI_REFERENCED"
			}
		}
		if w.Settings.Intent.Enabled {
			if w.Settings.Intent.ClassifierSource == id {
				return "", "AI_REFERENCED"
			}
			for _, src := range w.Settings.Intent.IntentTargets {
				if src == id {
					return "", "AI_REFERENCED"
				}
			}
		}
	}
	switch edit.Action {
	case "delete_provider":
		for _, route := range w.Routes {
			for _, m := range route.Members {
				if m.Provider == id {
					return "", "AI_REFERENCED"
				}
			}
		}
		err = a.db.DeleteAIItem(id, false)
		if err == nil {
			delete(a.pools, id)
			if a.authorization != nil && a.authorization.providerID == id {
				a.cancelAuthorization()
			}
		}
	case "delete_route":
		for _, route := range w.Routes {
			if route.ID == id {
				continue
			}
			for _, m := range route.Members {
				if m.Route == id {
					return "", "AI_REFERENCED"
				}
			}
		}
		err = a.db.DeleteAIItem(id, true)
	case "provider":
		p := edit.Provider
		p.Name = strings.TrimSpace(p.Name)
		p.BaseURL = strings.TrimRight(strings.TrimSpace(p.BaseURL), "/")
		old := aiProvider(w, id)
		// A regular provider edit (including older desktop clients) cannot
		// overwrite a separately selected exit.
		p.NetworkExit = model.AIExit{}
		if old != nil {
			p.NetworkExit = old.NetworkExit
		}
		if localAIProvider(p.BaseURL) {
			// Older editors may send a stale node when switching to localhost.
			// Do not resurrect it if the endpoint is changed back later.
			if p.NetworkExit.Mode != "direct" {
				p.NetworkExit = model.AIExit{}
			}
		} else if edit.NetworkExit.Mode != "" {
			exit, code := a.network.validate(edit.NetworkExit, true)
			if code != "" {
				return "", code
			}
			p.NetworkExit = exit
		}
		if id == "" {
			p.ID = "p-" + rand.Text()
		} else if old == nil {
			return "", "AI_CHANGED"
		}
		if !aiName(p.Name, 96) || len(p.BaseURL) > 2048 || len(p.Models) > 128 ||
			p.InputPrice < 0 || p.OutputPrice < 0 || p.CacheReadPrice < 0 || p.CacheWritePrice < 0 ||
			p.InputPrice > 1e6 || p.OutputPrice > 1e6 || p.CacheReadPrice > 1e6 || p.CacheWritePrice > 1e6 ||
			p.TimeoutSec < 0 || p.TimeoutSec > 1800 {
			return "", "AI_INVALID"
		}
		for _, m := range p.Models {
			if !aiName(m, 256) {
				return "", "AI_INVALID"
			}
		}
		for _, other := range w.Providers {
			if other.ID != id && strings.EqualFold(other.Name, p.Name) {
				return "", "AI_DUPLICATE"
			}
		}
		for _, project := range w.Settings.Projects {
			if project.Source == id && project.Model != "" && !slices.Contains(p.Models, project.Model) {
				return "", "AI_REFERENCED"
			}
		}
		if old != nil && old.Protocol != p.Protocol {
			for _, r := range w.Routes {
				for _, m := range r.Members {
					if m.Provider == id {
						return "", "AI_REFERENCED"
					}
				}
			}
		}
		if !preparePrices(&p, old) {
			return "", "AI_INVALID"
		}
		if code := a.saveProvider(w, p, old, edit); code != "" {
			return "", code
		}
	case "route":
		r := edit.Route
		r.Name = strings.TrimSpace(r.Name)
		if id == "" {
			r.ID = "r-" + rand.Text()
		} else if !slices.ContainsFunc(w.Routes, func(old model.AIRoute) bool { return old.ID == id }) {
			return "", "AI_CHANGED"
		}
		if code := validateRoute(w, r, id); code != "" {
			return "", code
		}
		err = a.db.SaveAIRoute(r)
	default:
		return "", "AI_INVALID"
	}
	if err != nil {
		return "", "AI_STORE"
	}
	logging.Info("ai.workspace.change", "AI workspace updated (%s)", edit.Action)
	if edit.Action == "route" || edit.Action == "delete_route" {
		a.emit("ai.route", map[string]any{"action": edit.Action, "id": id})
	} else {
		a.emit("ai.provider", map[string]any{"action": edit.Action, "id": id})
	}
	return "", ""
}

func (a *AIGateway) TestProvider(ctx context.Context, id string, syncModels ...bool) (model.AIProviderTestResult, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
	}
	if strings.TrimSpace(id) == "" {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_INVALID"
	}
	w, err := a.workspace()
	if err != nil {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_STORE"
	}
	p := aiProvider(w, id)
	if p == nil {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_CHANGED"
	}
	entry, code := a.providerEntry(w, *p)
	a.mu.Unlock()
	if code != "" {
		return model.AIProviderTestResult{}, code
	}
	selected, ok := entry.SelectAccount(time.Now())
	if !ok {
		return model.AIProviderTestResult{}, "AI_ACCOUNT_UNAVAILABLE"
	}
	result := gateway.ProbeProvider(ctx, selected)
	if len(syncModels) == 0 || !syncModels[0] {
		result.Models = nil
	} else if result.OK && len(result.Models) > 0 {
		// Never hold the workspace lock across I/O or replace concurrent edits.
		a.mu.Lock()
		defer a.mu.Unlock()
		if a.closed {
			return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
		}
		current, err := a.workspace()
		if err != nil {
			return model.AIProviderTestResult{}, "AI_STORE"
		}
		next := aiProvider(current, id)
		if next == nil || !next.Enabled || !reflect.DeepEqual(next, p) || !reflect.DeepEqual(current.Settings.NetworkExit, w.Settings.NetworkExit) {
			return model.AIProviderTestResult{}, "AI_CHANGED"
		}
		for _, name := range result.Models {
			if !aiName(name, 256) || slices.Contains(next.Models, name) {
				continue
			}
			if len(next.Models) >= 128 {
				result.More = true
				break
			}
			next.Models = append(next.Models, name)
			result.Added++
		}
		if result.Added > 0 {
			if a.db.SaveAIProvider(*next, nil, nil) != nil {
				return model.AIProviderTestResult{}, "AI_STORE"
			}
			a.emit("ai.provider", map[string]any{"action": "models_synced", "id": id, "count": result.Added})
		}
		result.Models = next.Models
	}
	logging.Info("ai.provider.test", "Provider directory check finished (ok=%t, status=%d, latency=%dms)", result.OK, result.StatusCode, result.LatencyMs)
	a.emit("ai.provider", map[string]any{
		"action":     "test",
		"id":         id,
		"ok":         result.OK,
		"kind":       result.Kind,
		"latency_ms": result.LatencyMs,
	})
	return result, ""
}

// ProbeDraftProvider fetches available model IDs for an unsaved provider draft
// without persisting credentials or mutating workspace state.
func (a *AIGateway) ProbeDraftProvider(ctx context.Context, req model.AIProviderTestRequest) (model.AIProviderTestResult, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_UNAVAILABLE"
	}
	if _, err := a.workspace(); err != nil {
		a.mu.Unlock()
		return model.AIProviderTestResult{}, "AI_STORE"
	}
	transport := a.network.provider("")
	a.mu.Unlock()

	proto := strings.TrimSpace(req.Protocol)
	if proto == "" {
		proto = "openai"
	}
	baseURL := strings.TrimRight(strings.TrimSpace(req.BaseURL), "/")
	key := strings.TrimSpace(req.APIKey)
	if !slices.Contains([]string{"openai", "anthropic", "gemini"}, proto) || len(baseURL) > 2048 || !gateway.ValidProviderAccount(baseURL, proto, "api_key", key, 0) {
		return model.AIProviderTestResult{}, "AI_INVALID"
	}
	entry := gateway.Entry{
		Provider: model.AIProvider{
			Protocol: proto,
			BaseURL:  baseURL,
			Enabled:  true,
		},
		AccountKind: "api_key",
		Key:         key,
		Transport:   transport,
	}
	result := gateway.ProbeProvider(ctx, entry)
	logging.Info("ai.provider.probe_draft", "Draft provider directory check finished (ok=%t, status=%d, count=%d, latency=%dms)", result.OK, result.StatusCode, result.ModelCount, result.LatencyMs)
	return result, ""
}

func validRouteStrategy(strategy string) bool {
	return slices.Contains([]string{
		"priority", "round_robin", "weighted", "cost", "latency", "sticky", "quota", "context",
	}, strategy)
}

func validateRoute(w *model.AIWorkspace, r model.AIRoute, existingID string) string {
	if !aiName(r.Name, 96) || len(r.Members) < 1 || len(r.Members) > 8 || !validRouteStrategy(r.Strategy) {
		return "AI_ROUTE"
	}
	for _, other := range w.Routes {
		if other.ID != existingID && strings.EqualFold(other.Name, r.Name) {
			return "AI_DUPLICATE"
		}
	}
	routeByID := make(map[string]model.AIRoute, len(w.Routes)+1)
	for _, existing := range w.Routes {
		routeByID[existing.ID] = existing
	}
	routeByID[r.ID] = r

	for i, m := range r.Members {
		if m.Weight < 0 || m.Weight > 1000 {
			return "AI_ROUTE"
		}
		isNested := strings.TrimSpace(m.Route) != ""
		if isNested {
			if m.Provider != "" || m.Model != "" {
				return "AI_ROUTE"
			}
			if m.Route == r.ID {
				return "AI_ROUTE_CYCLE"
			}
			if _, ok := routeByID[m.Route]; !ok {
				return "AI_ROUTE"
			}
			for _, prev := range r.Members[:i] {
				if prev.Route == m.Route {
					return "AI_ROUTE"
				}
			}
			continue
		}
		p := aiProvider(w, m.Provider)
		if p == nil || !p.Enabled || !aiName(m.Model, 256) {
			return "AI_ROUTE"
		}
		for _, prev := range r.Members[:i] {
			if prev.Route == "" && prev.Provider == m.Provider && prev.Model == m.Model {
				return "AI_ROUTE"
			}
		}
	}

	// DFS cycle detection and max nesting depth check (max depth 6).
	const maxNestingDepth = 6
	const (
		unvisited = 0
		visiting  = 1
		visited   = 2
	)
	state := make(map[string]int, len(routeByID))
	var dfs func(routeID string, depth int) string
	dfs = func(routeID string, depth int) string {
		if depth > maxNestingDepth {
			return "AI_ROUTE"
		}
		if state[routeID] == visiting {
			return "AI_ROUTE_CYCLE"
		}
		if state[routeID] == visited {
			return ""
		}
		state[routeID] = visiting
		cur, ok := routeByID[routeID]
		if !ok {
			return "AI_ROUTE"
		}
		for _, m := range cur.Members {
			if m.Route != "" {
				if code := dfs(m.Route, depth+1); code != "" {
					return code
				}
			}
		}
		state[routeID] = visited
		return ""
	}
	return dfs(r.ID, 0)
}

func canonicalModelGroupKey(modelID string) string {
	v := strings.TrimSpace(modelID)
	if idx := strings.LastIndex(v, "/"); idx >= 0 && idx+1 < len(v) {
		v = v[idx+1:]
	}
	return strings.ToLower(strings.TrimSpace(v))
}

func buildAutoGroupSuggestions(w *model.AIWorkspace) []model.AIAutoGroupSuggestion {
	type hit struct {
		providerID   string
		providerName string
		modelID      string
	}
	grouped := make(map[string][]hit)
	displayByKey := make(map[string]string)

	for _, p := range w.Providers {
		if !p.Enabled {
			continue
		}
		disabled := make(map[string]bool, len(p.ModelCatalog))
		seenModel := make(map[string]bool, len(p.Models)+len(p.ModelCatalog))
		var models []string
		for _, spec := range p.ModelCatalog {
			if spec.Disabled {
				disabled[spec.ID] = true
				continue
			}
			if spec.ID != "" && !seenModel[spec.ID] {
				seenModel[spec.ID] = true
				models = append(models, spec.ID)
			}
		}
		for _, id := range p.Models {
			if id == "" || disabled[id] || seenModel[id] {
				continue
			}
			seenModel[id] = true
			models = append(models, id)
		}
		seenKeyForProvider := make(map[string]bool, len(models))
		for _, mid := range models {
			key := canonicalModelGroupKey(mid)
			if key == "" || seenKeyForProvider[key] {
				continue
			}
			seenKeyForProvider[key] = true
			if _, ok := displayByKey[key]; !ok {
				display := mid
				if idx := strings.LastIndex(display, "/"); idx >= 0 && idx+1 < len(display) {
					display = display[idx+1:]
				}
				displayByKey[key] = display
			}
			grouped[key] = append(grouped[key], hit{
				providerID:   p.ID,
				providerName: p.Name,
				modelID:      mid,
			})
		}
	}

	routeMemberSig := func(members []model.AITarget) string {
		parts := make([]string, 0, len(members))
		for _, m := range members {
			if m.Route != "" {
				parts = append(parts, "r:"+m.Route)
			} else {
				parts = append(parts, m.Provider+"|"+m.Model)
			}
		}
		slices.Sort(parts)
		return strings.Join(parts, ",")
	}
	existingSigs := make(map[string]bool, len(w.Routes))
	existingNames := make(map[string]bool, len(w.Routes))
	for _, r := range w.Routes {
		existingSigs[routeMemberSig(r.Members)] = true
		existingNames[strings.ToLower(strings.TrimSpace(r.Name))] = true
	}

	out := make([]model.AIAutoGroupSuggestion, 0)
	for key, hits := range grouped {
		if len(hits) < 2 {
			continue
		}
		if len(hits) > 8 {
			hits = hits[:8]
		}
		members := make([]model.AITarget, 0, len(hits))
		providerNames := make([]string, 0, len(hits))
		for _, h := range hits {
			members = append(members, model.AITarget{
				Provider: h.providerID,
				Model:    h.modelID,
				Weight:   1,
			})
			providerNames = append(providerNames, h.providerName)
		}
		suggestedName := displayByKey[key] + " Group"
		if len(suggestedName) > 96 {
			suggestedName = suggestedName[:96]
		}
		sig := routeMemberSig(members)
		out = append(out, model.AIAutoGroupSuggestion{
			Key:           key,
			SuggestedName: suggestedName,
			Strategy:      "priority",
			Members:       members,
			ProviderNames: providerNames,
			Exists:        existingSigs[sig] || existingNames[strings.ToLower(suggestedName)],
		})
	}
	slices.SortFunc(out, func(a, b model.AIAutoGroupSuggestion) int {
		if len(a.Members) != len(b.Members) {
			if len(a.Members) > len(b.Members) {
				return -1
			}
			return 1
		}
		return strings.Compare(a.Key, b.Key)
	})
	return out
}

func uniqueRouteName(existing []model.AIRoute, base string) string {
	taken := make(map[string]bool, len(existing))
	for _, r := range existing {
		taken[strings.ToLower(strings.TrimSpace(r.Name))] = true
	}
	if !taken[strings.ToLower(base)] {
		return base
	}
	for i := 2; i < 100; i++ {
		cand := base + " (" + string(rune('0'+i/10)) + string(rune('0'+i%10)) + ")"
		if i < 10 {
			cand = base + " (" + string(rune('0'+i)) + ")"
		}
		if !taken[strings.ToLower(cand)] {
			return cand
		}
	}
	return base + "-" + rand.Text()[:4]
}

func (a *AIGateway) resolve(cfg model.AIStart) (gateway.Plan, string) {
	w, err := a.workspace()
	if err != nil {
		return gateway.Plan{ID: cfg.Source}, "AI_STORE"
	}
	return a.resolveWithWorkspace(w, cfg, map[string]bool{}, 0)
}

func (a *AIGateway) resolveWithWorkspace(w *model.AIWorkspace, cfg model.AIStart, visiting map[string]bool, depth int) (gateway.Plan, string) {
	plan := gateway.Plan{ID: cfg.Source}
	if cfg.Source == "" {
		return plan, "AI_INVALID"
	}
	if depth > 6 {
		return plan, "AI_ROUTE"
	}
	if cfg.Model != "" {
		p := aiProvider(w, cfg.Source)
		if p == nil || !slices.Contains(p.Models, cfg.Model) {
			return plan, "AI_CHANGED"
		}
	}
	var matchedRoute *model.AIRoute
	for i := range w.Routes {
		if w.Routes[i].ID == cfg.Source {
			matchedRoute = &w.Routes[i]
			break
		}
	}
	members := []model.AITarget{{Provider: cfg.Source, Model: cfg.Model, Weight: 1}}
	if matchedRoute != nil {
		if visiting[matchedRoute.ID] {
			return plan, "AI_ROUTE_CYCLE"
		}
		visiting[matchedRoute.ID] = true
		defer delete(visiting, matchedRoute.ID)
		plan.Name = matchedRoute.Name
		plan.Strategy = matchedRoute.Strategy
		plan.RoundRobin = matchedRoute.Strategy == "round_robin"
		members = matchedRoute.Members
	}
	for _, m := range members {
		if m.Route != "" {
			subPlan, code := a.resolveWithWorkspace(w, model.AIStart{Source: m.Route}, visiting, depth+1)
			if code != "" {
				return plan, code
			}
			plan.Entries = append(plan.Entries, gateway.Entry{
				SubPlan: &subPlan,
				Weight:  max(m.Weight, 1),
			})
			continue
		}
		p := aiProvider(w, m.Provider)
		if p == nil || !p.Enabled {
			return plan, "AI_CHANGED"
		}
		for _, spec := range p.ModelCatalog {
			if m.Model != "" && (spec.ID == m.Model || spec.Alias == m.Model) && spec.Disabled && cfg.Model != "" {
				return plan, "AI_CHANGED"
			}
		}
		entry, code := a.providerEntry(w, *p)
		if code != "" {
			return plan, code
		}
		entry.Model = m.Model
		entry.Weight = max(m.Weight, 1)
		plan.Entries = append(plan.Entries, entry)
	}
	return plan, ""
}

func (a *AIGateway) Switch(id, modelID string) string {
	return a.SwitchChecked(model.AIStart{Source: id, Model: modelID})
}
func (a *AIGateway) SwitchChecked(cfg model.AIStart) string {
	id := cfg.Source
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.active == nil {
		return "AI_STOPPED"
	}
	if id == "" {
		return "AI_INVALID"
	}
	w, err := a.workspace()
	if err != nil {
		return "AI_STORE"
	}
	if cfg.Instance != "" || cfg.Revision != "" {
		st := a.active.Status()
		if st.Instance != cfg.Instance || cfg.Revision != switchRevision(st, w) {
			return "AI_CHANGED"
		}
	}
	plan, code := a.resolveWithWorkspace(w, cfg, map[string]bool{}, 0)
	if code != "" {
		return code
	}
	if !hasAvailableAccount(plan) {
		return "AI_ACCOUNT_UNAVAILABLE"
	}
	if !a.active.Switch(plan) {
		return "AI_PROTOCOL"
	}
	logging.Info("ai.route.switch", "Updated active AI destination")
	a.emit("ai.gateway", gatewayEventPayload(a.active.Status()))
	return ""
}
