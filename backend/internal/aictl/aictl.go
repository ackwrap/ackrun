package aictl

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

// Client talks strictly to the local Ackwrap management API (/api/v1/ai).
type Client struct {
	BaseURL string
	Token   string
	HTTP    *http.Client
}

func NewClient(addr, token string) *Client {
	base := strings.TrimSpace(addr)
	if base == "" {
		base = strings.TrimSpace(os.Getenv("ACKWRAP_LISTEN_ADDR"))
	}
	if base == "" {
		base = "127.0.0.1:8080"
	}
	if !strings.HasPrefix(base, "http://") && !strings.HasPrefix(base, "https://") {
		base = "http://" + base
	}
	base = strings.TrimRight(base, "/")
	if token == "" {
		token = strings.TrimSpace(os.Getenv("ACKWRAP_API_TOKEN"))
	}
	return &Client{
		BaseURL: base,
		Token:   token,
		HTTP:    &http.Client{Timeout: 15 * time.Second},
	}
}

func (c *Client) doJSON(ctx context.Context, method, path string, body any, out any) error {
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.BaseURL+"/api/v1/ai"+path, r)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if c.Token != "" {
		req.Header.Set("Authorization", "Bearer "+c.Token)
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode/100 != 2 {
		var apiErr model.ErrorResponse
		if json.Unmarshal(raw, &apiErr) == nil && apiErr.Error.Message != "" {
			return fmt.Errorf("%s: %s", apiErr.Error.Code, apiErr.Error.Message)
		}
		return fmt.Errorf("HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	if out != nil {
		return json.Unmarshal(raw, out)
	}
	return nil
}

func (c *Client) Status(ctx context.Context) (model.AIStatus, error) {
	var st model.AIStatus
	err := c.doJSON(ctx, http.MethodGet, "/status", nil, &st)
	return st, err
}

func (c *Client) Quotas(ctx context.Context) (model.AIQuotas, error) {
	var q model.AIQuotas
	err := c.doJSON(ctx, http.MethodGet, "/quotas", nil, &q)
	return q, err
}

func (c *Client) Switch(ctx context.Context, target, modelName string) (model.AIStatus, error) {
	st, err := c.Status(ctx)
	if err != nil {
		return model.AIStatus{}, err
	}
	if !st.Running {
		return model.AIStatus{}, errors.New("AI gateway is stopped")
	}
	srcID, err := resolveTargetID(st.Workspace, target)
	if err != nil {
		return model.AIStatus{}, err
	}
	var next model.AIStatus
	err = c.doJSON(ctx, http.MethodPost, "/gateway/switch", model.AIStart{
		Instance: st.Instance,
		Revision: st.SwitchRevision,
		Source:   srcID,
		Model:    strings.TrimSpace(modelName),
	}, &next)
	return next, err
}

func (c *Client) UseProfile(ctx context.Context, nameOrID string) (model.AIStatus, error) {
	st, err := c.Status(ctx)
	if err != nil {
		return model.AIStatus{}, err
	}
	prof, err := resolveProfile(st.Workspace, nameOrID)
	if err != nil {
		return model.AIStatus{}, err
	}
	var next model.AIStatus
	err = c.doJSON(ctx, http.MethodPost, "/workspace", model.AIEdit{
		Action:         "profile_apply",
		ID:             prof.ID,
		Instance:       st.Instance,
		SwitchRevision: st.SwitchRevision,
		UpdatedAt:      prof.UpdatedAt,
	}, &next)
	return next, err
}

func resolveTargetID(w *model.AIWorkspace, query string) (string, error) {
	if w == nil {
		return "", errors.New("workspace unavailable")
	}
	q := strings.TrimSpace(query)
	for _, r := range w.Routes {
		if r.ID == q || strings.EqualFold(r.Name, q) {
			return r.ID, nil
		}
	}
	for _, p := range w.Providers {
		if p.ID == q || strings.EqualFold(p.Name, q) {
			return p.ID, nil
		}
	}
	return "", fmt.Errorf("target %q not found", query)
}

func resolveProfile(w *model.AIWorkspace, query string) (model.AIConfigProfile, error) {
	if w == nil {
		return model.AIConfigProfile{}, errors.New("workspace unavailable")
	}
	q := strings.TrimSpace(query)
	for _, p := range w.Settings.Profiles {
		if p.ID == q || strings.EqualFold(p.Name, q) {
			return p, nil
		}
	}
	return model.AIConfigProfile{}, fmt.Errorf("profile %q not found", query)
}

// Run executes the ackwrap-ai CLI/TUI command line.
func Run(ctx context.Context, args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("ackwrap-ai", flag.ContinueOnError)
	fs.SetOutput(stderr)
	addr := fs.String("addr", "", "Ackwrap management address (default ACKWRAP_LISTEN_ADDR or 127.0.0.1:8080)")
	token := fs.String("token", "", "API token (default ACKWRAP_API_TOKEN)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	rest := fs.Args()
	if len(rest) == 0 {
		printUsage(stdout)
		return 0
	}
	client := NewClient(*addr, *token)
	switch rest[0] {
	case "status":
		st, err := client.Status(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		printStatus(stdout, st)
		return 0
	case "quotas":
		q, err := client.Quotas(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		printQuotas(stdout, q)
		return 0
	case "providers":
		st, err := client.Status(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		if st.Workspace != nil {
			for _, p := range st.Workspace.Providers {
				mark := " "
				if p.ID == st.Source {
					mark = "*"
				}
				fmt.Fprintf(stdout, "%s %-22s  %-10s  accounts=%d  models=%d  (%s)\n", mark, p.Name, p.Protocol, len(p.Accounts), len(p.Models), p.ID)
			}
		}
		return 0
	case "routes":
		st, err := client.Status(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		if st.Workspace != nil {
			for _, r := range st.Workspace.Routes {
				mark := " "
				if r.ID == st.Source {
					mark = "*"
				}
				fmt.Fprintf(stdout, "%s %-22s  %-12s  members=%d  (%s)\n", mark, r.Name, r.Strategy, len(r.Members), r.ID)
			}
		}
		return 0
	case "profiles":
		st, err := client.Status(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		if st.Workspace != nil {
			for _, p := range st.Workspace.Settings.Profiles {
				fmt.Fprintf(stdout, "  %-22s  default=%s/%s  bindings=%d  (%s)\n", p.Name, p.DefaultSource, p.DefaultModel, len(p.Bindings), p.ID)
			}
		}
		return 0
	case "switch":
		if len(rest) < 2 {
			fmt.Fprintln(stderr, "usage: ackwrap-ai switch <provider-or-route> [model]")
			return 2
		}
		modelName := ""
		if len(rest) >= 3 {
			modelName = rest[2]
		}
		next, err := client.Switch(ctx, rest[1], modelName)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		fmt.Fprintf(stdout, "Switched gateway to %s", next.Source)
		if next.Model != "" {
			fmt.Fprintf(stdout, " / %s", next.Model)
		}
		fmt.Fprintln(stdout)
		return 0
	case "use":
		if len(rest) < 2 {
			fmt.Fprintln(stderr, "usage: ackwrap-ai use <profile-name-or-id>")
			return 2
		}
		next, err := client.UseProfile(ctx, rest[1])
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		fmt.Fprintf(stdout, "Applied profile (active target: %s", next.Source)
		if next.Model != "" {
			fmt.Fprintf(stdout, " / %s", next.Model)
		}
		fmt.Fprintln(stdout, ")")
		return 0
	case "tui":
		return runTUI(ctx, client, stdin, stdout, stderr)
	case "help", "-h", "--help":
		printUsage(stdout)
		return 0
	default:
		fmt.Fprintf(stderr, "unknown command %q\n", rest[0])
		printUsage(stderr)
		return 2
	}
}

func printUsage(w io.Writer) {
	fmt.Fprintln(w, "ackwrap-ai — local terminal controller for Ackwrap AI Workbench")
	fmt.Fprintln(w, "Commands:")
	fmt.Fprintln(w, "  status                       Show gateway status, active target and spend")
	fmt.Fprintln(w, "  quotas                       Query and display upstream account quotas")
	fmt.Fprintln(w, "  providers | routes | profiles  List configured targets and profiles")
	fmt.Fprintln(w, "  switch <target> [model]      Switch the running gateway default target")
	fmt.Fprintln(w, "  use <profile>                Apply a saved configuration profile")
	fmt.Fprintln(w, "  tui                          Launch interactive terminal menu")
}

func printStatus(w io.Writer, st model.AIStatus) {
	state := "stopped"
	if st.Running {
		state = fmt.Sprintf("running on 127.0.0.1:%d (%s)", st.Port, st.Protocol)
	}
	fmt.Fprintf(w, "Gateway : %s\n", state)
	if st.Source != "" {
		label := st.Source
		if st.Workspace != nil {
			for _, r := range st.Workspace.Routes {
				if r.ID == st.Source {
					label = r.Name + " [route]"
				}
			}
			for _, p := range st.Workspace.Providers {
				if p.ID == st.Source {
					label = p.Name
				}
			}
		}
		if st.Model != "" {
			label += " / " + st.Model
		}
		fmt.Fprintf(w, "Target  : %s\n", label)
	}
	fmt.Fprintf(w, "Traffic : %d req (%d failed), in=%d out=%d cache_read=%d\n", st.Requests, st.Failed, st.Input, st.Output, st.CacheRead)
	if st.Budget != nil {
		fmt.Fprintf(w, "Spend   : today=$%.4f  month=$%.4f\n", st.Budget.Day, st.Budget.Month)
	}
}

func printQuotas(w io.Writer, q model.AIQuotas) {
	if len(q.Providers) == 0 {
		fmt.Fprintln(w, "No quota entries available.")
		return
	}
	for _, p := range q.Providers {
		name := p.ProviderName
		if p.AccountName != "" {
			name += " · " + p.AccountName
		}
		if !p.Supported {
			fmt.Fprintf(w, "  %-28s  unsupported\n", name)
			continue
		}
		if p.Error != "" {
			fmt.Fprintf(w, "  %-28s  error=%s\n", name, p.Error)
			continue
		}
		parts := make([]string, 0, len(p.Windows))
		for _, win := range p.Windows {
			rem := max(0.0, 100.0-win.UsedPercent)
			parts = append(parts, fmt.Sprintf("%s=%.0f%% left", win.Name, rem))
		}
		fmt.Fprintf(w, "  %-28s  %s\n", name, strings.Join(parts, ", "))
	}
}

func runTUI(ctx context.Context, client *Client, stdin io.Reader, stdout, stderr io.Writer) int {
	sc := bufio.NewScanner(stdin)
	for {
		st, err := client.Status(ctx)
		if err != nil {
			fmt.Fprintln(stderr, "error:", err)
			return 1
		}
		fmt.Fprintln(stdout, "\n=== Ackwrap AI Workbench TUI ===")
		printStatus(stdout, st)
		type entry struct {
			kind  string
			id    string
			label string
		}
		var menu []entry
		if st.Workspace != nil {
			for _, p := range st.Workspace.Settings.Profiles {
				menu = append(menu, entry{kind: "profile", id: p.ID, label: "[profile] " + p.Name})
			}
			for _, r := range st.Workspace.Routes {
				menu = append(menu, entry{kind: "target", id: r.ID, label: "[route]   " + r.Name})
			}
			for _, p := range st.Workspace.Providers {
				if p.Enabled {
					menu = append(menu, entry{kind: "target", id: p.ID, label: "[prov]    " + p.Name})
				}
			}
		}
		for i, item := range menu {
			fmt.Fprintf(stdout, "  %d) %s\n", i+1, item.label)
		}
		fmt.Fprint(stdout, "Choose [1-N] switch/apply, [q] quotas, [r] refresh, [x] exit: ")
		if !sc.Scan() {
			return 0
		}
		cmd := strings.TrimSpace(sc.Text())
		switch strings.ToLower(cmd) {
		case "x", "exit", "quit":
			return 0
		case "", "r":
			continue
		case "q":
			q, err := client.Quotas(ctx)
			if err != nil {
				fmt.Fprintln(stderr, "error:", err)
			} else {
				printQuotas(stdout, q)
			}
		default:
			n, err := strconv.Atoi(cmd)
			if err != nil || n < 1 || n > len(menu) {
				fmt.Fprintln(stderr, "invalid selection")
				continue
			}
			pick := menu[n-1]
			if pick.kind == "profile" {
				if _, err := client.UseProfile(ctx, pick.id); err != nil {
					fmt.Fprintln(stderr, "error:", err)
				} else {
					fmt.Fprintf(stdout, "Applied %s\n", pick.label)
				}
			} else {
				if _, err := client.Switch(ctx, pick.id, ""); err != nil {
					fmt.Fprintln(stderr, "error:", err)
				} else {
					fmt.Fprintf(stdout, "Switched to %s\n", pick.label)
				}
			}
		}
	}
}
