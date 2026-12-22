//go:build with_ai

package service

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
)

// The portable file has its own format. Versioned, passphrase-sealed envelopes
// follow upstream internal/backup/backup.go (yetone, MIT, AI-Gateway-LICENSE.txt).
const aiArchiveFormat = "ackwrap-ai-v1"
const aiArchiveMax = 8 << 20

type aiEnvelope struct {
	Format string          `json:"format"`
	Salt   []byte          `json:"salt,omitempty"`
	Sealed []byte          `json:"sealed,omitempty"`
	Public json.RawMessage `json:"public,omitempty"`
	Digest string          `json:"digest,omitempty"`
}
type aiBundle struct {
	Counts    map[string]int          `json:"counts"`
	Omitted   []string                `json:"omitted"`
	Providers []model.AIProvider      `json:"providers"`
	Routes    []model.AIRoute         `json:"routes"`
	Profiles  []model.AIConfigProfile `json:"profiles"`
	Projects  []model.AIProject       `json:"projects"`
	Resources []model.AIResource      `json:"resources"`
	Day       float64                 `json:"daily_budget_usd"`
	Month     float64                 `json:"monthly_budget_usd"`
}

func portableProvider(p model.AIProvider, private bool) model.AIProvider {
	out := model.AIProvider{ID: p.ID, Name: p.Name, Protocol: p.Protocol, Models: p.Models, ModelCatalog: p.ModelCatalog, InputPrice: p.InputPrice, OutputPrice: p.OutputPrice, CacheReadPrice: p.CacheReadPrice, CacheWritePrice: p.CacheWritePrice, PriceFields: p.PriceFields, PriceUpdatedAt: p.PriceUpdatedAt, TimeoutSec: p.TimeoutSec}
	if private {
		out.BaseURL = p.BaseURL
	}
	return out
}
func portableProfile(p model.AIConfigProfile, private bool) model.AIConfigProfile {
	p.UpdatedAt = 0
	if !private {
		p.Description = ""
	}
	return p
}
func portableProject(p model.AIProject, private bool) model.AIProject {
	p.LastLaunch = 0
	p.LaunchModel = ""
	p.Revision = 0
	p.Pending = false
	if !private {
		p.Environment = ""
		p.Directory = ""
	}
	return p
}

// The manifest follows upstream's per-part export. Dependencies are based
// on the saved selections, so unrelated projects can be exported on their own.
func backupCounts(providers, routes, profiles, projects, resources int) map[string]int {
	return map[string]int{"provider": providers, "route": routes, "profile": profiles, "project": projects, "resource": resources, "budget": 1}
}
func (b aiBundle) counts() map[string]int {
	return backupCounts(len(b.Providers), len(b.Routes), len(b.Profiles), len(b.Projects), len(b.Resources))
}
func backupInventory(w *model.AIWorkspace, resourceCount int) model.AIBackupResult {
	out := model.AIBackupResult{
		Counts:   backupCounts(len(w.Providers), len(w.Routes), len(w.Settings.Profiles), len(w.Settings.Projects), resourceCount),
		Requires: map[string][]string{},
	}
	sources := make(map[string]string)
	for _, p := range w.Providers {
		sources[p.ID] = "provider"
	}
	for _, r := range w.Routes {
		sources[r.ID] = "route"
	}
	require := func(kind, id string) {
		if part := sources[id]; id != "" && part != "" && kind != part && !slices.Contains(out.Requires[kind], part) {
			out.Requires[kind] = append(out.Requires[kind], part)
		}
	}
	for _, r := range w.Routes {
		for _, m := range r.Members {
			require("route", m.Provider)
		}
	}
	for _, p := range w.Settings.Profiles {
		require("profile", p.DefaultSource)
		for _, c := range p.Bindings {
			require("profile", c.Source)
		}
	}
	for _, p := range w.Settings.Projects {
		require("project", p.Source)
	}
	return out
}

func selectedParts(inventory model.AIBackupResult, parts []string) (map[string]int, bool) {
	if parts == nil {
		return inventory.Counts, true
	}
	if len(parts) == 0 || len(parts) > len(inventory.Counts) {
		return nil, false
	}
	selected := make(map[string]int)
	for _, kind := range parts {
		count, ok := inventory.Counts[kind]
		if !ok {
			return nil, false
		}
		for _, dependency := range inventory.Requires[kind] {
			if !slices.Contains(parts, dependency) {
				return nil, false
			}
		}
		selected[kind] = count
	}
	return selected, len(selected) == len(parts)
}

func (b aiBundle) includes(part string) bool {
	_, ok := b.Counts[part]
	return ok
}

func (b aiBundle) validCounts() bool {
	actual := b.counts()
	if len(b.Counts) == 0 {
		return false
	}
	for kind, count := range b.Counts {
		if n, ok := actual[kind]; !ok || count != n {
			return false
		}
	}
	for kind, n := range actual {
		if kind != "budget" && n > 0 && !b.includes(kind) {
			return false
		}
	}
	return b.includes("budget") || b.Day == 0 && b.Month == 0
}

func (a *AIGateway) collectAI(w *model.AIWorkspace, resources []model.AIResourceInfo, counts map[string]int, private bool) (aiBundle, string) {
	b := aiBundle{Counts: counts}
	if b.includes("budget") {
		b.Day, b.Month = w.Settings.DailyBudgetUSD, w.Settings.MonthlyBudgetUSD
	}
	if b.includes("route") {
		b.Routes = w.Routes
	}
	if b.includes("provider") {
		for _, p := range w.Providers {
			b.Providers = append(b.Providers, portableProvider(p, private))
		}
	}
	if b.includes("profile") {
		for _, p := range w.Settings.Profiles {
			b.Profiles = append(b.Profiles, portableProfile(p, private))
		}
	}
	if b.includes("project") {
		for _, p := range w.Settings.Projects {
			b.Projects = append(b.Projects, portableProject(p, private))
		}
	}
	if !b.includes("resource") {
		return b, ""
	}
	for _, s := range resources {
		r := model.AIResource{AIResourceInfo: model.AIResourceInfo{ID: s.ID, Kind: s.Kind, Name: s.Name, Version: s.Version}}
		if private {
			data, code := a.readResource(w, s)
			if code != "" {
				return aiBundle{}, code
			}
			r.AIResourceDefinition = data.Current
		}
		b.Resources = append(b.Resources, r)
	}
	return b, ""
}
func aiArchiveCipher(pass string, salt []byte) (cipher.AEAD, error) {
	if len(salt) != 16 || len(pass) > 1024 || strings.TrimSpace(pass) == "" {
		return nil, errors.New("invalid archive parameters")
	}
	key, err := pbkdf2.Key(sha256.New, pass, salt, 600000, 32)
	if err != nil {
		return nil, err
	}
	defer clear(key)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCMWithRandomNonce(block)
}
func strictAIJSON(raw []byte, v any) bool {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	return dec.Decode(v) == nil && dec.Decode(new(any)) == io.EOF
}
func exportAI(b aiBundle, req model.AIBackupRequest) (model.AIBackupResult, string) {
	var result model.AIBackupResult
	env := aiEnvelope{Format: aiArchiveFormat}
	if b.Counts == nil {
		b.Counts = b.counts()
	}
	if !b.validCounts() {
		return result, "AI_ARCHIVE"
	}
	b.Omitted = []string{"accounts", "keys", "grants", "client_files", "sessions", "requests"}
	if !req.Private {
		b.Omitted = append(b.Omitted, "addresses", "paths", "descriptions", "resource_definitions")
	}
	for _, part := range []string{"provider", "route", "profile", "project", "resource", "budget"} {
		if !b.includes(part) {
			b.Omitted = append(b.Omitted, part)
		}
	}
	raw, err := json.Marshal(b)
	if err != nil || len(raw) > aiArchiveMax || len(b.Providers) > 512 || len(b.Routes) > 512 || len(b.Projects) > 512 || len(b.Profiles) > 32 || len(b.Resources) > 256 {
		return result, "AI_ARCHIVE"
	}
	if req.Private {
		env.Salt = make([]byte, 16)
		rand.Read(env.Salt)
		box, err := aiArchiveCipher(req.Password, env.Salt)
		if err != nil {
			return result, "AI_ARCHIVE"
		}
		env.Sealed = box.Seal(nil, nil, raw, []byte(env.Format))
	} else {
		env.Public = raw
		env.Digest = aiDigest(raw)
	}
	file, err := json.Marshal(env)
	if err != nil || len(file) > aiArchiveMax {
		return result, "AI_ARCHIVE"
	}
	result.Archive = file
	result.Private = req.Private
	return result, ""
}
func openAI(req model.AIBackupRequest) (aiBundle, bool, string) {
	var b aiBundle
	var env aiEnvelope
	if len(req.Archive) > aiArchiveMax || !strictAIJSON(req.Archive, &env) || env.Format != aiArchiveFormat {
		return b, false, "AI_ARCHIVE"
	}
	raw := []byte(env.Public)
	private := len(env.Sealed) > 0
	if private {
		if len(raw) != 0 || env.Digest != "" {
			return b, false, "AI_ARCHIVE"
		}
		box, err := aiArchiveCipher(req.Password, env.Salt)
		if err != nil {
			return b, false, "AI_ARCHIVE"
		}
		raw, err = box.Open(nil, nil, env.Sealed, []byte(env.Format))
		if err != nil {
			return b, false, "AI_ARCHIVE"
		}
	} else if len(env.Salt) != 0 || len(raw) == 0 || aiDigest(raw) != env.Digest {
		return b, false, "AI_ARCHIVE"
	}
	if len(raw) == 0 || raw[0] != '{' || !strictAIJSON(raw, &b) || !b.validCounts() || len(b.Providers) > 512 || len(b.Routes) > 512 || len(b.Resources) > 256 || len(b.Projects) > 512 || len(b.Profiles) > 32 || b.Day < 0 || b.Month < 0 || b.Day > 1e6 || b.Month > 1e6 {
		return aiBundle{}, false, "AI_ARCHIVE"
	}
	return b, private, ""
}
