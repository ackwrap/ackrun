//go:build with_ai

package service

import (
	"crypto/rand"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

var projectDistribution = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._ -]{0,127}$`)

func (a *AIGateway) projectTarget(w *model.AIWorkspace, p model.AIProject) (*gateway.Plan, string) {
	if p.Source == "" {
		if p.Model != "" {
			return nil, "AI_INVALID"
		}
		return nil, ""
	}
	plan, code := a.resolveWithWorkspace(w, model.AIStart{Source: p.Source, Model: p.Model}, map[string]bool{}, 0)
	if code != "" {
		return nil, code
	}
	if plan.Name == "" && p.Model == "" {
		return nil, "AI_INVALID"
	}
	if a.active != nil && !a.active.AcceptsPlan(plan, false) {
		return nil, "AI_INVALID"
	}
	return &plan, ""
}

func (a *AIGateway) syncProjectPlans(w *model.AIWorkspace) {
	if a.active == nil {
		return
	}
	plans := make(map[string]*gateway.Plan)
	for _, project := range w.Settings.Projects {
		if project.Pending {
			continue
		}
		if plan, code := a.projectTarget(w, project); code == "" && plan != nil {
			if strings.HasPrefix(project.LaunchModel, gateway.ProjectModelPrefix) {
				plan.ProjectID, plan.ProjectClient = project.ID, project.Client
				plans[project.LaunchModel] = plan
			}
		}
	}
	a.active.SetProjectPlans(plans)
}

func projectIndex(w *model.AIWorkspace, project model.AIProject) int {
	return slices.IndexFunc(w.Settings.Projects, func(p model.AIProject) bool { return p.ID == project.ID && p.Revision == project.Revision })
}

func (a *AIGateway) previewProject(ref model.AIProject, resume string) (map[string]any, string) {
	w, err := a.workspace()
	if err != nil {
		return nil, "AI_STORE"
	}
	i := projectIndex(w, ref)
	if i < 0 {
		return nil, "AI_PROJECT_CHANGED"
	}
	p := w.Settings.Projects[i]
	if p.Pending {
		return nil, "AI_PROJECT_CHANGED"
	}
	response := map[string]any{"project": p}
	if resume != "" {
		if len(resume) != 32 || p.LaunchModel == "" {
			return nil, "AI_SESSION_UNAVAILABLE"
		}
		req, err := a.db.AIResumeRequest(p.ID, resume, w.Settings.RetentionDays)
		if err != nil {
			return nil, "AI_STORE"
		}
		if !gateway.CanResumeConversation(p, req) {
			return nil, "AI_SESSION_UNAVAILABLE"
		}
		response["resume_id"] = req.ResumeID
	}
	if p.Source != "" {
		if a.active == nil {
			return nil, "AI_STOPPED"
		}
		plan, code := a.projectTarget(w, p)
		if code != "" {
			return nil, code
		}
		if !hasAvailableAccount(*plan) {
			return nil, "AI_ACCOUNT_UNAVAILABLE"
		}
		st := a.active.Status()
		response["instance"] = st.Instance
		response["port"] = st.Port
	}
	return response, ""
}

func (a *AIGateway) editProject(w *model.AIWorkspace, edit model.AIEdit) string {
	p := edit.Project
	settings := &w.Settings
	i := projectIndex(w, p)
	if i < 0 && (edit.Action != "project_save" || p.ID != "" || p.Revision != 0) {
		return "AI_PROJECT_CHANGED"
	}
	switch edit.Action {
	case "project_remove":
		if code := a.checkProjectResources(p.ID); code != "" {
			return code
		}
		settings.Projects = slices.Delete(settings.Projects, i, i+1)
	case "project_launched":
		if settings.Projects[i].Pending {
			return "AI_PROJECT_CHANGED"
		}
		settings.Projects[i].LastLaunch = time.Now().UnixMilli()
	case "project_save":
		p.Pending = false
		p.Name = strings.TrimSpace(p.Name)
		p.Directory = strings.TrimSpace(p.Directory)
		if strings.ContainsAny(p.Directory, `;"`) || !aiName(p.Name, 128) || !aiName(p.Directory, 4096) || !slices.Contains([]string{"codex", "claude", "gemini", "opencode"}, p.Client) {
			return "AI_INVALID"
		}
		if p.ReasoningEffort != "" && ((p.Client != "codex" && p.Client != "claude") || !slices.Contains([]string{"low", "medium", "high", "xhigh"}, p.ReasoningEffort)) {
			return "AI_INVALID"
		}
		switch {
		case p.Environment == "native":
			if !filepath.IsAbs(p.Directory) || strings.HasPrefix(filepath.ToSlash(p.Directory), "//") {
				return "AI_INVALID"
			}
			p.Directory = filepath.Clean(p.Directory)
		case strings.HasPrefix(p.Environment, "wsl:"):
			if !projectDistribution.MatchString(strings.TrimPrefix(p.Environment, "wsl:")) || !path.IsAbs(p.Directory) || strings.Contains(p.Directory, `\`) {
				return "AI_INVALID"
			}
			p.Directory = path.Clean(p.Directory)
		default:
			return "AI_INVALID"
		}
		for j, other := range settings.Projects {
			same := p.Directory == other.Directory
			if p.Environment == "native" && filepath.Separator == '\\' {
				same = strings.EqualFold(other.Directory, p.Directory)
			}
			if j != i && p.Client == other.Client && p.Environment == other.Environment && same {
				return "AI_PROJECT_DUPLICATE"
			}
		}
		if _, code := a.projectTarget(w, p); code != "" {
			return code
		}
		if i >= 0 {
			old := settings.Projects[i]
			if old.Client != p.Client || old.Environment != p.Environment || old.Directory != p.Directory {
				if code := a.checkProjectResources(p.ID); code != "" {
					return code
				}
			}
		}
		p.LaunchModel = ""
		if p.Source != "" {
			// Keep running terminals stable on a rename/favorite change. Invalidate
			// their alias if the launch target changes, never silently retarget it.
			if i >= 0 {
				old := settings.Projects[i]
				if old.Source == p.Source && old.Model == p.Model && old.Client == p.Client && old.Directory == p.Directory && old.Environment == p.Environment {
					p.LaunchModel = old.LaunchModel
				}
			}
			if p.LaunchModel == "" {
				p.LaunchModel = gateway.ProjectModelPrefix + rand.Text()
			}
		}
		p.Revision++
		if i < 0 {
			p.ID = rand.Text()
			p.LastLaunch = 0
			settings.Projects = append(settings.Projects, p)
		} else {
			p.LastLaunch = settings.Projects[i].LastLaunch
			settings.Projects[i] = p
		}
	}
	if a.db.SaveAISettings(*settings) != nil {
		return "AI_STORE"
	}
	if edit.Action != "project_launched" {
		a.syncProjectPlans(w)
	}
	logging.Info("ai.project.change", "Updated AI project (%s)", edit.Action)
	a.emit("ai.gateway", map[string]any{"action": edit.Action})
	return ""
}
