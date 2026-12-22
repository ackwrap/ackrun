//go:build with_ai

package service

import (
	"bytes"
	"encoding/json"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/pelletier/go-toml/v2"
)

func TestAIResourceLifecycle(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	const text = "fixture resource text for privacy test"
	edit := func(e model.AIEdit, want string) {
		t.Helper()
		if code := svc.Edit(e); code != want {
			t.Fatalf("%s: %s, wanted %s", e.Action, code, want)
		}
	}
	list := func() []model.AIResourceInfo {
		t.Helper()
		res, code := svc.Preview(model.AIEdit{Action: "resource_list"})
		if code != "" {
			t.Fatal(code)
		}
		raw, _ := json.Marshal([]any{res, svc.Status()})
		if bytes.Contains(raw, []byte(text)) {
			t.Fatal("body in public index")
		}
		return res["resources"].([]model.AIResourceInfo)
	}
	r := model.AIResource{AIResourceInfo: model.AIResourceInfo{Kind: "skill", Name: "fixture"}, AIResourceDefinition: model.AIResourceDefinition{Body: text, Description: "test skill"}}
	save := model.AIEdit{Action: "resource_save", Resource: r}
	edit(save, "")
	edit(save, "AI_DUPLICATE")
	first := list()[0]
	encrypted, _, err := db.AIResourceData(first.ID, first.Revision)
	if err != nil || bytes.Contains(encrypted, []byte(text)) || len(encrypted) == 0 {
		t.Fatal("unprotected definition")
	}
	save.Resource.AIResourceInfo = first
	save.Resource.Body = "next"
	edit(save, "")
	edit(save, "AI_RESOURCE_CHANGED")
	info := list()[0]
	result, code := svc.Preview(model.AIEdit{Action: "resource_read", Resource: model.AIResource{AIResourceInfo: info}})
	if code != "" || result["previous"].(*model.AIResourceDefinition).Body != text || !strings.Contains(result["outputs"].(map[string]string)["codex"], "next") {
		t.Fatal("backup, version or output")
	}
	p := model.AIProject{Name: "Example", Directory: t.TempDir(), Environment: "native", Client: "codex"}
	edit(model.AIEdit{Action: "project_save", Project: p}, "")
	p = svc.Status().Workspace.Settings.Projects[0]
	bind := model.AIEdit{Action: "resource_assign", Resource: model.AIResource{AIResourceInfo: info}, ResourceEnv: "native", Project: p, ResourceChanges: []model.AIResourceBinding{{Client: "claude", Digest: strings.Repeat("a", 64)}}}
	edit(bind, "AI_INVALID")
	bind.ResourceChanges[0].Client = "codex"
	edit(bind, "")
	edit(bind, "AI_RESOURCE_CHANGED")
	bind.Resource.AIResourceInfo = list()[0]
	if len(bind.Resource.Bindings) != 1 || bind.Resource.Bindings[0].Version != 2 {
		t.Fatal("bad receipt")
	}
	edit(model.AIEdit{Action: "resource_remove", Resource: bind.Resource}, "AI_RESOURCE_ASSIGNED")
	edit(model.AIEdit{Action: "project_remove", Project: p}, "AI_RESOURCE_ASSIGNED")
	moved := p
	moved.Directory = t.TempDir()
	edit(model.AIEdit{Action: "project_save", Project: moved}, "AI_RESOURCE_ASSIGNED")
	bind.ResourceChanges[0].Digest = ""
	edit(bind, "")
	edit(model.AIEdit{Action: "project_remove", Project: p}, "")
	edit(model.AIEdit{Action: "resource_remove", Resource: model.AIResource{AIResourceInfo: list()[0]}}, "")
	if len(list()) != 0 {
		t.Fatal("resource was not removed")
	}
}

func TestAIResourceMissingKeyDoesNotReplaceIt(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	edit := model.AIEdit{Action: "resource_save", Resource: model.AIResource{AIResourceInfo: model.AIResourceInfo{Kind: "instruction", Name: "test"}, AIResourceDefinition: model.AIResourceDefinition{Body: "demo"}}}
	if code := svc.Edit(edit); code != "" {
		t.Fatal(code)
	}
	key := svc.paths.AISecretKeyPath()
	if err := os.Remove(key); err != nil {
		t.Fatal(err)
	}
	edit.Resource.Name = "other"
	if code := svc.Edit(edit); code != "AI_SECRET" {
		t.Fatal("missing key silently replaced")
	}
	if _, err := os.Stat(key); !os.IsNotExist(err) {
		t.Fatal("key was recreated")
	}
}

func TestAIResourceFormats(t *testing.T) {
	r := model.AIResource{AIResourceInfo: model.AIResourceInfo{Kind: "agent", Name: "review"}, AIResourceDefinition: model.AIResourceDefinition{Description: "Review a patch", Body: "Check details.\n\nKeep examples.", Model: "demo"}}
	raw, err := renderResource(r, "codex")
	var role map[string]any
	if err != nil || toml.Unmarshal([]byte(raw), &role) != nil || role["developer_instructions"] != r.Body+"\n" || role["model"] != "demo" {
		t.Fatal("role not readable")
	}
	r.Tools = []string{"Read", "Grep"}
	if !slices.Equal(resourceClients(r), []string{"claude"}) {
		t.Fatal("tool permissions were lost")
	}
	r.Model = "provider/model"
	if len(resourceClients(r)) != 0 {
		t.Fatal("model restrictions bypassed")
	}
	r.Model = "demo"
	raw, _ = renderResource(r, "claude")
	if !strings.Contains(raw, `tools: ["Read", "Grep"]`) {
		t.Fatal("missing tools")
	}
	r.Kind = "rule"
	r.AIResourceDefinition = model.AIResourceDefinition{Body: "test", Paths: []string{"src/**/*.go"}}
	raw, _ = renderResource(r, "claude")
	if !strings.Contains(raw, `paths: ["src/**/*.go"]`) || len(resourceClients(r)) != 1 {
		t.Fatal("rule scope changed")
	}
	r.Kind = "mcp"
	r.AIResourceDefinition = model.AIResourceDefinition{Transport: "http", URL: "https://fixture.invalid/mcp"}
	for _, id := range resourceClients(r) {
		raw, _ = renderResource(r, id)
		m := map[string]any{}
		if json.Unmarshal([]byte(raw), &m) != nil || id == "gemini" && m["httpUrl"] != r.URL || id != "gemini" && m["url"] != r.URL {
			t.Fatal("invalid HTTP server", id)
		}
	}
	r.Transport = "sse"
	if slices.Contains(resourceClients(r), "codex") {
		t.Fatal("unsupported transport")
	}
	for _, v := range []string{"file:///path", "https://user@fixture.invalid", "https://fixture.invalid/?auth=test"} {
		r.URL = v
		if len(resourceClients(r)) > 0 {
			t.Fatal("unsupported endpoint")
		}
	}
	r.AIResourceDefinition = model.AIResourceDefinition{Transport: "stdio", Command: "demo", Args: []string{"a b", "tail"}}
	raw, _ = renderResource(r, "opencode")
	if !strings.Contains(raw, `"command":["demo","a b","tail"]`) {
		t.Fatal("arguments were flattened")
	}
	r.Args = []string{"--token", "fixture"}
	if len(resourceClients(r)) > 0 {
		t.Fatal("inline authentication")
	}
	for _, name := range []string{"../bad", "com1", "name.md", "bad\n", "a--b", "ackrun", "ackwrap-ssh"} {
		r.Name = name
		r.Args = nil
		if len(resourceClients(r)) != 0 {
			t.Fatal("unsafe or reserved name")
		}
	}
	parsed, code := importResourceSkill("---\r\nname: Example Skill\r\ndescription: Sample\r\n---\r\nDemo")
	if code != "" || parsed["resource"].(model.AIResource).Name != "example-skill" {
		t.Fatal("standalone skill import")
	}
	if _, code := importResourceSkill("---\nno: value\n---\nbody"); code != "AI_INVALID" {
		t.Fatal("invalid skill accepted")
	}
}
