//go:build with_ai

package service

import (
	"crypto/rand"
	"encoding/json"
	"net/url"
	"regexp"
	"slices"
	"strings"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/goccy/go-yaml"
)

type resourceData struct {
	Current  model.AIResourceDefinition
	Previous *model.AIResourceDefinition
}

var (
	resourceDigest     = regexp.MustCompile(`^[a-f0-9]{64}$`)
	resourceDeviceName = regexp.MustCompile(`^(con|prn|aux|nul|com[1-9]|lpt[1-9])$`)
	resourceToolName   = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,96}$`)
	resourceSecret     = regexp.MustCompile(`(?i)(--?(api[-_]?key|password|token|secret)(=|$)|bearer\s|(^|\s)([\w-]*(api[_-]?key|token|password|secret))=|://[^/\s]+@)`)
)

// Capabilities are explicit. A client which cannot represent a constraint
// must not receive a less restricted version of the resource.
func resourceClients(s model.AIResource) []string {
	all := []string{"codex", "claude", "gemini", "opencode"}
	if s.Name == "" || len(s.Name) > 64 || specName(s.Name) != s.Name || resourceDeviceName.MatchString(s.Name) {
		return nil
	}
	if len(s.Description) > 1024 || s.Description != "" && !aiName(s.Description, 1024) || len(s.Body) > 48<<10 || strings.Contains(s.Body, "\x00") {
		return nil
	}
	if s.Kind != "agent" && (s.Model != "" || len(s.Tools) > 0) || s.Kind != "rule" && len(s.Paths) > 0 {
		return nil
	}
	if s.Kind != "mcp" && (s.Transport != "" || s.URL != "" || s.Command != "" || len(s.Args) > 0 || strings.TrimSpace(s.Body) == "") {
		return nil
	}
	switch s.Kind {
	case "skill":
		if strings.TrimSpace(s.Description) == "" {
			return nil
		}
	case "instruction":
		if strings.Contains(s.Body, "<!-- ackwrap:") {
			return nil
		}
	case "rule":
		if len(s.Paths) > 32 {
			return nil
		}
		for _, p := range s.Paths {
			if !aiName(p, 256) {
				return nil
			}
		}
		return []string{"claude"}
	case "agent":
		if strings.TrimSpace(s.Description) == "" || len(s.Tools) > 64 || s.Model != "" && !aiName(s.Model, 256) {
			return nil
		}
		for _, tool := range s.Tools {
			if !resourceToolName.MatchString(tool) {
				return nil
			}
		}
		if len(s.Tools) > 0 {
			if strings.Contains(s.Model, "/") {
				return nil
			}
			return []string{"claude"}
		}
		if s.Model != "" {
			if strings.Contains(s.Model, "/") {
				return []string{"opencode"}
			}
			return []string{"codex", "claude", "gemini"}
		}
	case "mcp":
		if s.Body != "" || s.Name == "ackrun" || s.Name == "ackwrap-ssh" {
			return nil
		}
		switch s.Transport {
		case "http", "sse":
			u, err := url.Parse(s.URL)
			if err != nil || !aiName(s.URL, 2048) || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Scheme != "http" && u.Scheme != "https") || s.Command != "" || len(s.Args) > 0 {
				return nil
			}
			if s.Transport == "sse" {
				return []string{"claude", "gemini", "opencode"}
			}
		case "stdio":
			if !aiName(s.Command, 1024) || strings.TrimSpace(s.Command) == "" || len(s.Args) > 64 || s.URL != "" || resourceSecret.MatchString(s.Command) {
				return nil
			}
			for _, arg := range s.Args {
				if !aiName(arg, 1024) || resourceSecret.MatchString(arg) || strings.Contains(arg, "://") && strings.ContainsAny(arg, "?#") {
					return nil
				}
			}
		default:
			return nil
		}
	default:
		return nil
	}
	return all
}

func importResourceSkill(raw string) (map[string]any, string) {
	raw = strings.ReplaceAll(strings.TrimPrefix(raw, "\ufeff"), "\r\n", "\n")
	header, body, ok := strings.Cut(strings.TrimPrefix(raw, "---\n"), "\n---\n")
	if !strings.HasPrefix(raw, "---\n") || !ok || len(header) > 8192 {
		return nil, "AI_INVALID"
	}
	var fields struct {
		Name        string `yaml:"name"`
		Description string `yaml:"description"`
	}
	if yaml.Unmarshal([]byte(header), &fields) != nil {
		return nil, "AI_INVALID"
	}
	s := model.AIResource{AIResourceInfo: model.AIResourceInfo{Kind: "skill", Name: specName(fields.Name)}, AIResourceDefinition: model.AIResourceDefinition{Description: strings.TrimSpace(fields.Description), Body: strings.TrimSpace(body)}}
	if len(resourceClients(s)) == 0 {
		return nil, "AI_INVALID"
	}
	return map[string]any{"resource": s}, ""
}

func (a *AIGateway) checkProjectResources(id string) string {
	items, err := a.db.AIResources()
	if err != nil {
		return "AI_STORE"
	}
	for _, r := range items {
		for _, b := range r.Bindings {
			if b.ProjectID == id {
				return "AI_RESOURCE_ASSIGNED"
			}
		}
	}
	return ""
}

func findResource(items []model.AIResourceInfo, ref model.AIResource) (model.AIResourceInfo, bool) {
	for _, s := range items {
		if s.ID == ref.ID && s.Revision == ref.Revision {
			return s, true
		}
	}
	return model.AIResourceInfo{}, false
}

func (a *AIGateway) readResource(w *model.AIWorkspace, s model.AIResourceInfo) (resourceData, string) {
	var out resourceData
	data, nonce, err := a.db.AIResourceData(s.ID, s.Revision)
	if err != nil {
		return out, "AI_STORE"
	}
	cipher, err := a.cipherForAI(w)
	if err != nil {
		return out, "AI_SECRET"
	}
	plain, err := cipher.decrypt(s.ID, "ai_resource", data, nonce)
	if err != nil || json.Unmarshal(plain, &out) != nil {
		return out, "AI_SECRET"
	}
	return out, ""
}

func (a *AIGateway) previewResource(edit model.AIEdit) (map[string]any, string) {
	if edit.Action == "resource_skill_import" {
		return importResourceSkill(edit.Sample)
	}
	w, err := a.workspace()
	if err != nil {
		return nil, "AI_STORE"
	}
	items, err := a.db.AIResources()
	if err != nil {
		return nil, "AI_STORE"
	}
	if edit.Action == "resource_list" {
		return map[string]any{"resources": items}, ""
	}
	info, ok := findResource(items, edit.Resource)
	if !ok {
		return nil, "AI_RESOURCE_CHANGED"
	}
	data, code := a.readResource(w, info)
	if code != "" {
		return nil, code
	}
	r := model.AIResource{AIResourceInfo: info, AIResourceDefinition: data.Current}
	outputs := map[string]string{}
	for _, client := range resourceClients(r) {
		body, err := renderResource(r, client)
		if err != nil {
			return nil, "AI_INVALID"
		}
		outputs[client] = body
	}
	return map[string]any{"resource": r, "previous": data.Previous, "outputs": outputs}, ""
}

func bindResource(w *model.AIWorkspace, info *model.AIResourceInfo, edit model.AIEdit) string {
	env := edit.ResourceEnv
	if env != "native" && (!strings.HasPrefix(env, "wsl:") || !projectDistribution.MatchString(strings.TrimPrefix(env, "wsl:"))) {
		return "AI_INVALID"
	}
	project := edit.Project.ID
	client := ""
	if project != "" {
		i := projectIndex(w, edit.Project)
		if i < 0 || w.Settings.Projects[i].Environment != env {
			return "AI_PROJECT_CHANGED"
		}
		client = w.Settings.Projects[i].Client
	}
	if len(edit.ResourceChanges) < 1 || len(edit.ResourceChanges) > 4 {
		return "AI_INVALID"
	}
	seen := map[string]bool{}
	for _, change := range edit.ResourceChanges {
		if seen[change.Client] || client != "" && change.Client != client {
			return "AI_INVALID"
		}
		seen[change.Client] = true
		i := slices.IndexFunc(info.Bindings, func(b model.AIResourceBinding) bool {
			return b.Client == change.Client && b.Environment == env && b.ProjectID == project
		})
		if change.Digest == "" {
			if i < 0 {
				return "AI_RESOURCE_CHANGED"
			}
			info.Bindings = slices.Delete(info.Bindings, i, i+1)
			continue
		}
		if !slices.Contains(info.Clients, change.Client) || !resourceDigest.MatchString(change.Digest) {
			return "AI_INVALID"
		}
		change.Environment, change.ProjectID, change.Version = env, project, info.Version
		if i >= 0 {
			info.Bindings[i] = change
		} else {
			info.Bindings = append(info.Bindings, change)
		}
	}
	return ""
}

func (a *AIGateway) editResource(w *model.AIWorkspace, edit model.AIEdit) string {
	items, err := a.db.AIResources()
	if err != nil {
		return "AI_STORE"
	}
	r := edit.Resource
	info, found := findResource(items, r)
	if !found && (edit.Action != "resource_save" || r.ID != "" || r.Revision != 0) {
		return "AI_RESOURCE_CHANGED"
	}
	var data resourceData
	if edit.Action == "resource_remove" {
		if len(info.Bindings) != 0 {
			return "AI_RESOURCE_ASSIGNED"
		}
		ok, err := a.db.DeleteAIResource(info.ID, info.Revision)
		if err != nil {
			return "AI_STORE"
		}
		if !ok {
			return "AI_RESOURCE_CHANGED"
		}
	} else {
		if found {
			var code string
			data, code = a.readResource(w, info)
			if code != "" {
				return code
			}
		}
		if edit.Action == "resource_save" {
			clients := resourceClients(r)
			if len(clients) == 0 {
				return "AI_INVALID"
			}
			if !found {
				if len(items) >= 256 {
					return "AI_INVALID"
				}
				info.ID = rand.Text()
			} else {
				if info.Kind != r.Kind || len(info.Bindings) > 0 && info.Name != r.Name {
					return "AI_RESOURCE_ASSIGNED"
				}
				for _, b := range info.Bindings {
					if !slices.Contains(clients, b.Client) {
						return "AI_RESOURCE_ASSIGNED"
					}
				}
				previous := data.Current
				data.Previous = &previous
			}
			for _, item := range items {
				if item.ID != info.ID && item.Kind == r.Kind && item.Name == r.Name {
					return "AI_DUPLICATE"
				}
			}
			info.Name, info.Kind, info.Clients = r.Name, r.Kind, clients
			info.Version++
			info.HasPrevious = data.Previous != nil
			data.Current = r.AIResourceDefinition
		} else if code := bindResource(w, &info, edit); code != "" {
			return code
		}
		info.Revision++
		cipher, err := a.cipherForAI(w)
		if err != nil {
			return "AI_SECRET"
		}
		raw, err := json.Marshal(data)
		if err != nil {
			return "AI_STORE"
		}
		enc, nonce, err := cipher.encrypt(info.ID, "ai_resource", raw)
		if err != nil {
			return "AI_SECRET"
		}
		ok, err := a.db.SaveAIResource(info, enc, nonce)
		if err != nil {
			return "AI_STORE"
		}
		if !ok {
			return "AI_RESOURCE_CHANGED"
		}
	}
	logging.Info("ai.resource.change", "Updated desktop AI library (%s, %s)", edit.Action, info.Kind)
	a.emit("ai.gateway", map[string]any{"action": edit.Action})
	return ""
}
