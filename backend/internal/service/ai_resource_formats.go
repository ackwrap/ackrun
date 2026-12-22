//go:build with_ai

package service

// Adapted from yetone/magpie internal/library/{subagents,rules,skill_specname,mcp}.go
// at 757c20deefb6a63d4462174c5f91a192145c65c5. Copyright (c) 2026 yetone.
// MIT, see ../ai/gateway/AI-Gateway-LICENSE.txt. Keep file access on the desktop.
// The library accepts no inline authentication or environment dictionaries.
import (
	"bytes"
	"encoding/json"
	"strings"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/pelletier/go-toml/v2"
)

func yamlStr(s string) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s)
	return strings.TrimSuffix(b.String(), "\n")
}

func yamlList(xs []string) string {
	q := make([]string, len(xs))
	for i, x := range xs {
		q[i] = yamlStr(x)
	}
	return "[" + strings.Join(q, ", ") + "]"
}

func frontmatter(kv [][2]string, body string) []byte {
	var b strings.Builder
	b.WriteString("---\n")
	for _, p := range kv {
		if p[0] == "" {
			b.WriteString(p[1] + "\n") // a key as a file wrote it
			continue
		}
		b.WriteString(p[0] + ": " + p[1] + "\n")
	}
	b.WriteString("---\n\n")
	b.WriteString(strings.TrimRight(body, "\n") + "\n")
	return []byte(b.String())
}

func plainRule(body string) []byte {
	if strings.HasPrefix(body, "---") {
		return frontmatter(nil, body)
	}
	return []byte(strings.TrimRight(body, "\n") + "\n")
}

// specName is n as the spec takes a name: lower case, each run of anything
// but a letter or digit one hyphen, none at either end, at most 64 long.
// "" when nothing of it is left (a name in another script).
func specName(n string) string {
	var b strings.Builder
	gap := false
	for _, r := range strings.ToLower(n) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			if gap && b.Len() > 0 {
				b.WriteByte('-')
			}
			gap = false
			b.WriteRune(r)
			continue
		}
		gap = true
	}
	return cutName(b.String(), 64)
}

// cutName is s cut to at most max bytes, with no hyphen left at its end.
func cutName(s string, max int) string {
	if len(s) > max {
		s = s[:max]
	}
	return strings.TrimRight(s, "-")
}

func codexRole(s model.AIResource) (string, error) {
	b, err := toml.Marshal(struct {
		Name                  string `toml:"name"`
		Description           string `toml:"description"`
		Model                 string `toml:"model,omitempty"`
		DeveloperInstructions string `toml:"developer_instructions,multiline"`
	}{s.Name, s.Description, s.Model, strings.TrimRight(s.Body, "\n") + "\n"})
	return string(b), err
}

// Render only the managed member. The desktop merges it with the user's file.
func resourceMCP(s model.AIResource, client string) (string, error) {
	entry := map[string]any{}
	add := func(k string, v any) { entry[k] = v }
	remote := s.Transport != "stdio"
	if s.Args == nil {
		s.Args = []string{}
	}
	switch client {
	case "claude":
		add("type", s.Transport)
		if remote {
			add("url", s.URL)
		} else {
			add("command", s.Command)
			add("args", s.Args)
		}
	case "gemini":
		switch s.Transport {
		case "http":
			add("httpUrl", s.URL)
		case "sse":
			add("url", s.URL)
		default:
			add("command", s.Command)
			add("args", s.Args)
		}
	case "opencode":
		if remote {
			add("type", "remote")
			add("url", s.URL)
		} else {
			add("type", "local")
			add("command", append([]string{s.Command}, s.Args...))
		}
		add("enabled", true)
	case "codex":
		if remote {
			add("url", s.URL)
		} else {
			add("command", s.Command)
			add("args", s.Args)
		}
	}
	raw, err := json.Marshal(entry)
	return string(raw), err
}

func renderResource(s model.AIResource, client string) (string, error) {
	switch s.Kind {
	case "mcp":
		return resourceMCP(s, client)
	case "instruction":
		return strings.TrimRight(s.Body, "\r\n"), nil
	case "rule":
		if len(s.Paths) == 0 {
			return string(plainRule(s.Body)), nil
		}
		return string(frontmatter([][2]string{{"paths", yamlList(s.Paths)}}, s.Body)), nil
	case "agent":
		if client == "codex" {
			return codexRole(s)
		}
	}
	fields := [][2]string{{"name", yamlStr(s.Name)}, {"description", yamlStr(s.Description)}}
	if s.Kind == "agent" {
		if client == "opencode" {
			fields = [][2]string{{"description", yamlStr(s.Description)}, {"mode", "subagent"}}
		}
		if s.Model != "" {
			fields = append(fields, [2]string{"model", yamlStr(s.Model)})
		}
		if len(s.Tools) > 0 {
			fields = append(fields, [2]string{"tools", yamlList(s.Tools)})
		}
	}
	return string(frontmatter(fields, s.Body)), nil
}
