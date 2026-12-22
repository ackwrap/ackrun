//go:build with_ai

package service

import (
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/store"
)

type aiImportPlan struct {
	model.AIBackupResult
	applying bool
	choices  map[string]string
	change   store.AIImport
	names    map[string]bool
	ids      map[string]string
	pending  map[string]bool
}

func (p *aiImportPlan) item(kind, name string, exists, same, copyable bool) *model.AIBackupItem {
	row := model.AIBackupItem{Kind: kind, Name: name, Key: fmt.Sprintf("%s-%d", kind, len(p.Items)), State: "new", Choice: "add"}
	if same {
		row.State = "same"
		row.Choice = "skip"
	} else if exists {
		row.State = "conflict"
		row.Choice = "skip"
		row.CanCopy = copyable
		if v := p.choices[row.Key]; v == "replace" || v == "copy" && copyable {
			row.Choice = v
		}
	}
	p.Items = append(p.Items, row)
	return &p.Items[len(p.Items)-1]
}

// Send only field categories for conflicts. Paths, provider addresses and
// command bodies must never become part of a preview.
func difference(row *model.AIBackupItem, field string, changed bool) {
	if row.State == "conflict" && changed {
		row.Differences = append(row.Differences, field)
	}
}
func (p *aiImportPlan) copyName(row *model.AIBackupItem, kind, name string, limit int) string {
	for i := 2; ; i++ {
		suffix := fmt.Sprintf("-%d", i)
		for len(name)+len(suffix) > limit {
			name = strings.TrimSuffix(name, string([]rune(name)[len([]rune(name))-1]))
		}
		candidate := name + suffix
		key := kind + "/" + strings.ToLower(candidate)
		if !p.names[key] {
			p.names[key] = true
			row.CopyName = candidate
			return candidate
		}
	}
}
func (p *aiImportPlan) choicesOK() bool {
	for key, choice := range p.choices {
		if !slices.ContainsFunc(p.Items, func(it model.AIBackupItem) bool {
			return it.Key == key && it.State == "conflict" && it.Choice == choice
		}) {
			return false
		}
	}
	return true
}
func aiProviderValid(v model.AIProvider, private bool) bool {
	if !aiName(v.Name, 96) || len(v.Models) > 128 || len(v.ModelCatalog) > 128 || v.TimeoutSec < 0 || v.TimeoutSec > 1800 ||
		!slices.Contains([]string{"openai", "anthropic", "gemini"}, v.Protocol) || !validPriceFields(v.PriceFields) {
		return false
	}
	if v.BaseURL != "" && (!private || len(v.BaseURL) > 2048 || !gateway.ValidProvider(v.BaseURL, v.Protocol, "placeholder", 0)) {
		return false
	}
	for _, x := range []float64{v.InputPrice, v.OutputPrice, v.CacheReadPrice, v.CacheWritePrice} {
		if x < 0 || x > 1e6 {
			return false
		}
	}
	for _, name := range v.Models {
		if !aiName(name, 256) {
			return false
		}
	}
	for _, m := range v.ModelCatalog {
		if !aiName(m.ID, 256) || len(m.Alias) > 256 || m.ContextWindow < 0 || !validPriceFields(m.PriceFields) {
			return false
		}
		for _, x := range []float64{m.InputPrice, m.OutputPrice, m.CacheReadPrice, m.CacheWritePrice} {
			if x < 0 || x > 1e6 {
				return false
			}
		}
	}
	return true
}

func (a *AIGateway) planAIImport(p *aiImportPlan, w *model.AIWorkspace, resources []model.AIResourceInfo, b aiBundle) string {
	p.names = map[string]bool{}
	p.ids = map[string]string{}
	p.pending = map[string]bool{}
	seen := map[string]bool{}
	reserve := func(kind, name string) { p.names[kind+"/"+strings.ToLower(name)] = true }
	check := func(kind, id, name string) bool {
		key := kind + "/" + strings.ToLower(name)
		if !aiName(id, 128) || !aiName(name, 128) || seen[key] || seen["id/"+id] {
			return false
		}
		reserve(kind, name)
		seen[key] = true
		seen["id/"+id] = true
		return true
	}
	for _, v := range w.Providers {
		reserve("provider", v.Name)
	}
	for _, r := range w.Routes {
		reserve("route", r.Name)
	}
	for _, v := range w.Settings.Profiles {
		reserve("profile", v.Name)
	}
	for _, v := range resources {
		reserve(v.Kind, v.Name)
	}
	for _, v := range b.Providers {
		if !check("provider", v.ID, v.Name) || !aiProviderValid(v, p.Private) {
			return "AI_ARCHIVE"
		}
	}
	for _, v := range b.Routes {
		if !check("route", v.ID, v.Name) {
			return "AI_ARCHIVE"
		}
	}
	for _, v := range b.Profiles {
		if !check("profile", v.ID, v.Name) {
			return "AI_ARCHIVE"
		}
	}
	for _, v := range b.Resources {
		if !check(v.Kind, v.ID, v.Name) {
			return "AI_ARCHIVE"
		}
	}
	for _, v := range w.Settings.Projects {
		reserve("project", v.Name)
	}
	if code := a.planProviders(p, w, b); code != "" {
		return code
	}
	if code := a.planRoutes(p, w, b); code != "" {
		return code
	}
	s := w.Settings
	s.Profiles = slices.Clone(s.Profiles)
	s.Projects = slices.Clone(s.Projects)
	if code := p.planProfiles(&s, b); code != "" {
		return code
	}
	if code := a.planProjects(p, &s, b); code != "" {
		return code
	}
	if b.includes("budget") {
		row := p.item("budget", "", s.DailyBudgetUSD > 0 || s.MonthlyBudgetUSD > 0, s.DailyBudgetUSD == b.Day && s.MonthlyBudgetUSD == b.Month, false)
		difference(row, "daily", s.DailyBudgetUSD != b.Day)
		difference(row, "monthly", s.MonthlyBudgetUSD != b.Month)
		if row.Choice != "skip" {
			s.DailyBudgetUSD = b.Day
			s.MonthlyBudgetUSD = b.Month
			p.change.Settings = &s
			p.Changes++
		}
	}
	if code := a.planResources(p, w, resources, b); code != "" {
		return code
	}
	if !p.choicesOK() {
		return "AI_PLAN_CHANGED"
	}
	return ""
}

func (a *AIGateway) planProviders(p *aiImportPlan, w *model.AIWorkspace, b aiBundle) string {
	for _, v := range b.Providers {
		oldID := v.ID
		v = portableProvider(v, p.Private)
		i := slices.IndexFunc(w.Providers, func(x model.AIProvider) bool { return strings.EqualFold(x.Name, v.Name) })
		var old model.AIProvider
		if i >= 0 {
			old = w.Providers[i]
			v.ID = old.ID
		}
		row := p.item("provider", v.Name, i >= 0, i >= 0 && aiDigest(portableProvider(old, p.Private)) == aiDigest(v), true)
		if row.State == "conflict" {
			prev := portableProvider(old, p.Private)
			difference(row, "name", prev.Name != v.Name)
			difference(row, "endpoint", prev.Protocol != v.Protocol || prev.BaseURL != v.BaseURL)
			difference(row, "models", !slices.Equal(prev.Models, v.Models) || aiDigest(prev.ModelCatalog) != aiDigest(v.ModelCatalog))
			difference(row, "timeout", prev.TimeoutSec != v.TimeoutSec)
			difference(row, "pricing", prev.InputPrice != v.InputPrice || prev.OutputPrice != v.OutputPrice || prev.CacheReadPrice != v.CacheReadPrice || prev.CacheWritePrice != v.CacheWritePrice || !slices.Equal(prev.PriceFields, v.PriceFields) || prev.PriceUpdatedAt != v.PriceUpdatedAt)
		}
		switch row.Choice {
		case "skip":
			v = old
		case "replace":
			if a.active != nil && a.active.Uses(old.ID) {
				return "AI_IN_USE"
			}
			// Never redirect local credentials or change local authorization.
			if old.Protocol != v.Protocol || v.BaseURL != "" && old.BaseURL != "" && old.BaseURL != v.BaseURL {
				return "AI_NEW_KEY"
			}
			if old.BaseURL != "" {
				v.BaseURL = old.BaseURL
			}
			v.Enabled = old.Enabled
			v.NetworkExit = old.NetworkExit
			v.PreferredAccount = old.PreferredAccount
			v.RequiresAccount = old.RequiresAccount
			for _, pr := range w.Settings.Projects {
				if pr.Source == old.ID && pr.Model != "" && !slices.Contains(v.Models, pr.Model) {
					return "AI_REFERENCED"
				}
			}
		default:
			if row.Choice == "copy" {
				v.Name = p.copyName(row, "provider", v.Name, 96)
			}
			v.ID = "p-" + rand.Text()
			v.RequiresAccount = true
		}
		p.ids[oldID] = v.ID
		row.Pending = !v.Enabled || v.RequiresAccount && !slices.ContainsFunc(old.Accounts, func(c model.AIAccount) bool {
			return c.Enabled && (c.ExpiresAt == 0 || c.ExpiresAt > time.Now().UnixMilli())
		})
		p.pending[v.ID] = row.Pending
		if row.Choice != "skip" {
			p.change.Providers = append(p.change.Providers, v)
			p.Changes++
		}
	}
	return ""
}

func (a *AIGateway) planRoutes(p *aiImportPlan, w *model.AIWorkspace, b aiBundle) string {
	// Allocate all target IDs before resolving nested groups. A copy can be
	// referenced by a group earlier in the file.
	routeRows := make(map[string]int)
	existing := make(map[string]model.AIRoute)
	for _, r := range w.Routes {
		existing[strings.ToLower(r.Name)] = r
	}
	for _, r := range b.Routes {
		old, found := existing[strings.ToLower(r.Name)]
		routeRows[r.ID] = len(p.Items)
		row := p.item("route", r.Name, found, false, true)
		if found && row.Choice != "copy" {
			p.ids[r.ID] = old.ID
		} else {
			p.ids[r.ID] = "r-" + rand.Text()
		}
	}
	// A missing dependency blocks its dependants, not unrelated additions.
	for pass := 0; pass < len(b.Routes); pass++ {
		changed := false
		for _, r := range b.Routes {
			if p.ids[r.ID] == "" {
				continue
			}
			for _, m := range r.Members {
				if (m.Route == "") == (m.Provider == "") {
					return "AI_ROUTE"
				}
				if m.Route != "" && p.ids[m.Route] == "" || m.Provider != "" && p.ids[m.Provider] == "" {
					delete(p.ids, r.ID)
					markMissing(&p.Items[routeRows[r.ID]])
					changed = true
					break
				}
			}
		}
		if !changed {
			break
		}
	}
	routes := slices.Clone(w.Routes)
	for _, r := range b.Routes {
		row := &p.Items[routeRows[r.ID]]
		if row.State == "missing" {
			continue
		}
		r.ID = p.ids[r.ID]
		for j, m := range r.Members {
			if m.Route != "" {
				r.Members[j].Route = p.ids[m.Route]
			} else {
				r.Members[j].Provider = p.ids[m.Provider]
			}
		}
		if row.State == "conflict" {
			old := existing[strings.ToLower(r.Name)]
			difference(row, "name", old.Name != r.Name)
			difference(row, "strategy", old.Strategy != r.Strategy)
			difference(row, "targets", !slices.Equal(old.Members, r.Members))
		}
		if row.Choice == "copy" {
			r.Name = p.copyName(row, "route", r.Name, 96)
		}
		i := slices.IndexFunc(routes, func(x model.AIRoute) bool { return x.ID == r.ID })
		if i >= 0 && aiDigest(routes[i]) == aiDigest(r) {
			row.State = "same"
			row.Choice = "skip"
			row.CanCopy = false
		}
		if row.Choice == "skip" {
			continue
		}
		if i >= 0 {
			if a.active != nil && a.active.Uses(r.ID) {
				return "AI_IN_USE"
			}
			routes[i] = r
		} else {
			routes = append(routes, r)
		}
		p.change.Routes = append(p.change.Routes, r)
		p.Changes++
	}
	// Validate graph structure even for disabled placeholders. Runtime
	// resolution still checks whether an account is usable.
	graph := model.AIWorkspace{Providers: append(slices.Clone(w.Providers), p.change.Providers...), Routes: routes}
	for i := range graph.Providers {
		graph.Providers[i].Enabled = true
	}
	for _, r := range routes {
		if code := validateRoute(&graph, r, r.ID); code != "" {
			return code
		}
	}
	for round := 0; round <= 6; round++ {
		for _, r := range routes {
			for _, m := range r.Members {
				if p.pending[m.Provider] || p.pending[m.Route] {
					p.pending[r.ID] = true
				}
			}
		}
	}
	for id, index := range routeRows {
		if p.ids[id] != "" {
			p.Items[index].Pending = p.pending[p.ids[id]]
		}
	}
	return ""
}

func markMissing(row *model.AIBackupItem) {
	row.State = "missing"
	row.Choice = "skip"
	row.Pending = true
	row.CanCopy = false
}
func (p *aiImportPlan) planProfiles(s *model.AISettings, b aiBundle) string {
	for _, v := range b.Profiles {
		if !validClientSnapshots(v.Clients) || len(v.Bindings) > 4 || !aiName(v.Name, 96) || len(v.Description) > 256 || len(v.DefaultModel) > 256 {
			return "AI_ARCHIVE"
		}
		v = portableProfile(v, p.Private)
		pending := false
		if v.DefaultSource != "" && p.ids[v.DefaultSource] == "" || slices.ContainsFunc(v.Bindings, func(binding model.AIClientBinding) bool { return binding.Source != "" && p.ids[binding.Source] == "" }) {
			markMissing(p.item("profile", v.Name, false, false, false))
			continue
		}
		if v.DefaultSource != "" {
			v.DefaultSource = p.ids[v.DefaultSource]
			pending = p.pending[v.DefaultSource]
		}
		for j, binding := range v.Bindings {
			if !validClientSnapshots([]model.AIClientSnapshot{{Client: binding.Client, Model: binding.Model, SlotModels: binding.SlotModels, ReasoningEffort: binding.ReasoningEffort}}) {
				return "AI_ARCHIVE"
			}
			if binding.Source != "" {
				v.Bindings[j].Source = p.ids[binding.Source]
				pending = pending || p.pending[v.Bindings[j].Source]
			}
		}
		i := slices.IndexFunc(s.Profiles, func(x model.AIConfigProfile) bool { return strings.EqualFold(x.Name, v.Name) })
		same := false
		if i >= 0 {
			v.ID = s.Profiles[i].ID
			same = aiDigest(portableProfile(s.Profiles[i], p.Private)) == aiDigest(v)
		}
		row := p.item("profile", v.Name, i >= 0, same, true)
		if i >= 0 {
			old := portableProfile(s.Profiles[i], p.Private)
			difference(row, "name", old.Name != v.Name)
			difference(row, "description", old.Description != v.Description)
			difference(row, "targets", old.DefaultSource != v.DefaultSource || old.DefaultModel != v.DefaultModel)
			difference(row, "clients", aiDigest(old.Bindings) != aiDigest(v.Bindings) || aiDigest(old.Clients) != aiDigest(v.Clients))
		}
		row.Pending = pending
		if row.Choice == "skip" {
			continue
		}
		v.UpdatedAt = time.Now().UnixMilli()
		if row.Choice == "replace" {
			v.UpdatedAt = max(v.UpdatedAt, s.Profiles[i].UpdatedAt+1)
			s.Profiles[i] = v
		} else {
			if row.Choice == "copy" {
				v.Name = p.copyName(row, "profile", v.Name, 96)
			}
			v.ID = "prof-" + rand.Text()
			s.Profiles = append(s.Profiles, v)
		}
		if len(s.Profiles) > 32 {
			return "AI_INVALID"
		}
		p.change.Settings = s
		p.Changes++
	}
	return ""
}

func (a *AIGateway) planProjects(p *aiImportPlan, s *model.AISettings, b aiBundle) string {
	for _, v := range b.Projects {
		if !aiName(v.Name, 128) || !slices.Contains([]string{"codex", "claude", "gemini", "opencode"}, v.Client) || len(v.Directory) > 4096 || len(v.Environment) > 256 || len(v.Model) > 256 {
			return "AI_INVALID"
		}
		v = portableProject(v, p.Private)
		if v.Source != "" {
			v.Source = p.ids[v.Source]
			if v.Source == "" {
				markMissing(p.item("project", v.Name, false, false, false))
				continue
			}
		}
		i := slices.IndexFunc(s.Projects, func(x model.AIProject) bool { return x.Client == v.Client && strings.EqualFold(x.Name, v.Name) })
		same := false
		if i >= 0 {
			v.ID = s.Projects[i].ID
			same = aiDigest(portableProject(s.Projects[i], p.Private)) == aiDigest(v)
		}
		row := p.item("project", v.Name, i >= 0, same, true)
		if i >= 0 {
			old := portableProject(s.Projects[i], p.Private)
			difference(row, "name", old.Name != v.Name)
			difference(row, "path", old.Environment != v.Environment || old.Directory != v.Directory)
			difference(row, "targets", old.Source != v.Source || old.Model != v.Model || old.ReasoningEffort != v.ReasoningEffort)
			difference(row, "favorite", old.Favorite != v.Favorite)
		}
		row.Pending = row.Choice != "skip" || i >= 0 && s.Projects[i].Pending
		if row.Choice == "skip" {
			continue
		}
		v.Pending = true
		if v.Environment == "" {
			v.Environment = "native"
		}
		if row.Choice == "replace" {
			if code := a.checkProjectResources(v.ID); code != "" {
				return code
			}
			if a.active != nil && s.Projects[i].LaunchModel != "" {
				return "AI_IN_USE"
			}
			v.Revision = s.Projects[i].Revision + 1
			s.Projects[i] = v
		} else {
			if row.Choice == "copy" {
				v.Name = p.copyName(row, "project", v.Name, 128)
			}
			v.ID = rand.Text()
			v.Revision = 1
			s.Projects = append(s.Projects, v)
		}
		p.change.Settings = s
		p.Changes++
	}
	return ""
}

func (a *AIGateway) planResources(p *aiImportPlan, w *model.AIWorkspace, resources []model.AIResourceInfo, b aiBundle) string {
	count := len(resources)
	for _, v := range b.Resources {
		if specName(v.Name) != v.Name || len(v.Name) > 64 || !slices.Contains([]string{"skill", "mcp", "instruction", "rule", "agent"}, v.Kind) {
			return "AI_ARCHIVE"
		}
		i := slices.IndexFunc(resources, func(x model.AIResourceInfo) bool { return x.Name == v.Name && x.Kind == v.Kind })
		if !p.Private {
			row := p.item("resource", v.Name, false, false, false)
			row.State = "index"
			row.Choice = "skip"
			row.Pending = i < 0
			continue
		}
		clients := resourceClients(v)
		if len(clients) == 0 {
			return "AI_ARCHIVE"
		}
		var old resourceData
		if i >= 0 {
			var code string
			old, code = a.readResource(w, resources[i])
			if code != "" {
				return code
			}
		}
		row := p.item("resource", v.Name, i >= 0, i >= 0 && aiDigest(old.Current) == aiDigest(v.AIResourceDefinition), true)
		difference(row, "definition", true)
		if row.Choice == "skip" {
			continue
		}
		info := model.AIResourceInfo{ID: rand.Text(), Revision: 1, Version: 1, Name: v.Name, Kind: v.Kind, Clients: clients}
		data := resourceData{Current: v.AIResourceDefinition}
		if row.Choice == "replace" {
			prev := resources[i]
			if len(prev.Bindings) > 0 {
				return "AI_RESOURCE_ASSIGNED"
			}
			info.ID = prev.ID
			info.Revision = prev.Revision + 1
			info.Version = prev.Version + 1
			info.HasPrevious = true
			data.Previous = &old.Current
		} else {
			count++
			if count > 256 {
				return "AI_INVALID"
			}
			if row.Choice == "copy" {
				info.Name = p.copyName(row, v.Kind, v.Name, 64)
			}
		}
		if p.applying {
			box, err := a.cipherForAI(w)
			if err != nil {
				return "AI_SECRET"
			}
			raw, err := json.Marshal(data)
			if err != nil {
				return "AI_ARCHIVE"
			}
			sealed, nonce, err := box.encrypt(info.ID, "ai_resource", raw)
			if err != nil {
				return "AI_SECRET"
			}
			p.change.Resources = append(p.change.Resources, store.AIImportResource{Info: info, Data: sealed, Nonce: nonce})
		}
		p.Changes++
	}
	return ""
}

func (a *AIGateway) Backup(req model.AIBackupRequest) (model.AIBackupResult, string) {
	var out model.AIBackupResult
	if a.db == nil || len(req.Choices) > 2048 {
		return out, "AI_UNAVAILABLE"
	}
	var bundle aiBundle
	var private bool
	switch req.Action {
	case "preview", "apply":
		var code string
		bundle, private, code = openAI(req)
		if code != "" {
			return out, code
		}
	case "manifest", "export", "undo":
	default:
		return out, "AI_INVALID"
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return out, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		return out, "AI_STORE"
	}
	if req.Action == "undo" {
		if !a.db.HasAIUndo() {
			return out, "AI_PLAN_CHANGED"
		}
		box, err := a.cipherForAI(w)
		if err != nil {
			return out, "AI_SECRET"
		}
		err = a.db.UndoAIImport(func(data, nonce []byte) ([]byte, error) { return box.decrypt("workspace", "ai_undo", data, nonce) }, func(id string) bool { return a.active != nil && a.active.Uses(id) })
		if errors.Is(err, store.ErrAIImportChanged) {
			return out, "AI_PLAN_CHANGED"
		}
		if err != nil {
			return out, "AI_STORE"
		}
		a.importedAI("undo", 1)
		return out, ""
	}
	resources, err := a.db.AIResources()
	if err != nil {
		return out, "AI_STORE"
	}
	if req.Action == "manifest" || req.Action == "export" {
		inventory := backupInventory(w, len(resources))
		if req.Action == "manifest" || req.Plan != "" {
			stamp, err := a.db.AIImportStamp()
			if err != nil {
				return out, "AI_STORE"
			}
			inventory.Plan = aiDigest(stamp)
			if req.Action == "manifest" {
				return inventory, ""
			}
			if req.Plan != inventory.Plan {
				return out, "AI_PLAN_CHANGED"
			}
		}
		counts, ok := selectedParts(inventory, req.Parts)
		if !ok {
			return out, "AI_ARCHIVE"
		}
		b, code := a.collectAI(w, resources, counts, req.Private)
		if code != "" {
			return out, code
		}
		result, code := exportAI(b, req)
		if code == "" {
			logging.Info("ai.backup.export", "Exported AI settings (private=%t)", req.Private)
		}
		return result, code
	}
	stamp, err := a.db.AIImportStamp()
	if err != nil {
		return out, "AI_STORE"
	}
	plan := aiImportPlan{choices: req.Choices, applying: req.Action == "apply"}
	plan.Plan = aiDigest([]any{stamp, req.Archive, req.Choices})
	plan.Private = private
	plan.Counts = bundle.Counts
	if plan.applying && plan.Plan != req.Plan {
		return out, "AI_PLAN_CHANGED"
	}
	if code := a.planAIImport(&plan, w, resources, bundle); code != "" {
		return out, code
	}
	if !plan.applying || plan.Changes == 0 {
		return plan.AIBackupResult, ""
	}
	box, err := a.cipherForAI(w)
	if err != nil {
		return out, "AI_SECRET"
	}
	err = a.db.ApplyAIImport(plan.change, stamp, func(raw []byte) ([]byte, []byte, error) { return box.encrypt("workspace", "ai_undo", raw) })
	if errors.Is(err, store.ErrAIImportChanged) {
		return out, "AI_PLAN_CHANGED"
	}
	if err != nil {
		logging.Error("ai.backup.apply", "Could not restore AI backup")
		return out, "AI_STORE"
	}
	a.importedAI("apply", plan.Changes)
	return plan.AIBackupResult, ""
}

func (a *AIGateway) importedAI(action string, count int) {
	// Credentials and bindings were never part of the import. Keep live
	// pools so a later account revocation reaches every in-flight plan.
	if a.authorization != nil {
		w, err := a.workspace()
		if err != nil || aiProvider(w, a.authorization.providerID) == nil {
			a.cancelAuthorization()
		}
	}
	a.syncGatewayRuntimeLocked()
	logging.Info("ai.backup."+action, "AI workspace changed (%d)", count)
	a.emit("ai.gateway", map[string]any{"action": "backup_" + action, "count": count})
}
