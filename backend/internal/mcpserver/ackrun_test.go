package mcpserver

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAckrunToolMappingAndErrorResults(t *testing.T) {
	api := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer synthetic-admin" {
			t.Error("internal API authentication missing")
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/api/v1/node-groups/reorder", "/api/v1/dns/servers/reorder", "/api/v1/dns/rules/reorder":
			body, _ := io.ReadAll(r.Body)
			if r.Method != http.MethodPost || string(body) != "[2,1]" {
				t.Errorf("ordering request did not use an ID array: %s", body)
			}
			_, _ = io.WriteString(w, `{"success":true}`)
		case "/api/v1/rules/geo/lookup":
			if r.URL.Query().Get("target") != "example.invalid" || r.URL.Query().Get("dns_server") != "192.0.2.53" {
				t.Error("Geo lookup query not forwarded")
			}
			_, _ = io.WriteString(w, `{}`)
		case "/api/v1/nodes":
			if r.URL.Query().Get("enabled") != "false" || r.URL.Query().Get("subscription_id") != "9007199254740991" {
				t.Error("query lost explicit false or integer precision")
			}
			_, _ = io.WriteString(w, `{"items":[{"name":"fixture","raw":"synthetic-secret","raw_json":"synthetic-secret"}]}`)
		case "/api/v1/config/generate":
			_, _ = io.WriteString(w, `{"valid":false,"error":"synthetic check failed","config":{"password":"synthetic-secret","uuid":"synthetic-uuid","obfs":"synthetic-obfs","obfs_param":"synthetic-obfs-param","protocol_param":"synthetic-proto-param","encryption":"synthetic-enc","plugin_opts":"synthetic-plugin","headers":{"Authorization":"Bearer synthetic-header","Proxy-Authorization":"Basic synthetic-proxy-header"}}}`)
		case "/api/v1/node-groups/9999":
			w.WriteHeader(http.StatusNotFound)
			_, _ = io.WriteString(w, `{"error":{"code":"NOT_FOUND","message":"fixture missing"}}`)
		default:
			t.Errorf("unexpected API route: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			_, _ = io.WriteString(w, `{}`)
		}
	})
	server := NewAckrunServer(api, "synthetic-admin")
	httpServer := httptest.NewServer(mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true}))
	defer httpServer.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	client := mcp.NewClient(&mcp.Implementation{Name: "mapping-fixture", Version: "1"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{Endpoint: httpServer.URL, MaxRetries: -1}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	tools, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	bypassFound := false
	applyDescription := ""
	for _, tool := range tools.Tools {
		switch tool.Name {
		case "ackrun_set_traffic_bypass":
			bypassFound = true
			schema, err := json.Marshal(tool.InputSchema)
			if err != nil || strings.Contains(string(schema), "confirm_device_protection") {
				t.Fatal("MCP must not authorize firewall exemptions")
			}
		case "ackrun_install_core":
			t.Fatal("obsolete standalone-core install is still advertised")
		case "ackrun_apply_config":
			applyDescription = tool.Description
		}
	}
	if !bypassFound {
		t.Fatal("missing bypass tool")
	}
	if !strings.Contains(applyDescription, "does not reload the core") || !strings.Contains(applyDescription, "reload_core_config") {
		t.Fatal("save tool does not explain explicit reload")
	}
	for _, tc := range []struct {
		name      string
		args      map[string]any
		wantError bool
	}{
		{"reorder_node_groups", map[string]any{"ids": []int64{2, 1}}, false},
		{"reorder_dns_servers", map[string]any{"ids": []int64{2, 1}}, false},
		{"reorder_dns_rules", map[string]any{"ids": []int64{2, 1}}, false},
		{"lookup_geo", map[string]any{"target": "example.invalid", "dns_server": "192.0.2.53"}, false},
		{"list_nodes", map[string]any{"enabled": false, "subscription_id": int64(9007199254740991)}, false},
		{"generate_config", map[string]any{}, true},
		{"get_node_group", map[string]any{"id": 9999}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "ackrun_" + tc.name, Arguments: tc.args})
			if err != nil || result.IsError != tc.wantError {
				t.Fatalf("tool result mismatch: err=%v", err)
			}
			encoded, _ := json.Marshal(result)
			for _, leaked := range []string{"synthetic-secret", "synthetic-uuid", "synthetic-obfs", "synthetic-obfs-param", "synthetic-proto-param", "synthetic-enc", "synthetic-plugin", "synthetic-header", "synthetic-proxy-header"} {
				if strings.Contains(string(encoded), leaked) {
					t.Fatalf("ordinary tool response exposed credential %q", leaked)
				}
			}
		})
	}
	if _, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "ackrun_list_nodes", Arguments: map[string]any{"subscription_id": int64(9007199254740993)}}); err == nil {
		t.Fatal("an ID outside the exact JSON integer range was accepted")
	}
}

func TestAckrunAPIResponseLimitsAndContext(t *testing.T) {
	for _, tc := range []struct {
		name string
		body string
	}{
		{"oversize", strings.Repeat("x", (4<<20)+1)},
		{"non JSON", "unexpected html"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			executor := apiExecutor{handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, tc.body) })}
			if _, _, err := executor.call(context.Background(), http.MethodGet, apiCall{path: "/runtime"}); err == nil {
				t.Fatal("unbounded or invalid response accepted")
			}
		})
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	executor := apiExecutor{handler: http.HandlerFunc(func(http.ResponseWriter, *http.Request) { t.Fatal("canceled request dispatched") })}
	if _, _, err := executor.call(ctx, http.MethodGet, apiCall{path: "/runtime"}); err == nil {
		t.Fatal("cancellation ignored")
	}
}

func TestAckrunPolicyFilteringAndCompactDiagnose(t *testing.T) {
	api := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/api/v1/runtime":
			_, _ = io.WriteString(w, `{"status":"running","version":"1.14.7","token":"synthetic-secret"}`)
		case "/api/v1/runtime/network":
			_, _ = io.WriteString(w, `{"tun":{"status":"verified","message":"ok"}}`)
		case "/api/v1/settings/local-traffic-protection":
			_, _ = io.WriteString(w, `{"supported":true,"enabled":false,"status":"disabled"}`)
		case "/api/v1/config/status":
			_, _ = io.WriteString(w, `{"exists":true,"valid":true}`)
		case "/api/v1/logs/core", "/api/v1/logs/tool":
			_, _ = io.WriteString(w, `{"items":[{"message":"ok"}]}`)
		case "/api/v1/subscriptions":
			_, _ = io.WriteString(w, `[{"id":1,"name":"fixture-sub","url":"https://provider.invalid/sub?token=synthetic-sub-token","node_count":3,"sync_status":"success"}]`)
		case "/api/v1/subscriptions/1":
			_, _ = io.WriteString(w, `{"id":1,"name":"renamed"}`)
		case "/api/v1/rules/subscriptions":
			_, _ = io.WriteString(w, `[{"id":2,"name":"rule-sub","url":"https://rules.invalid/ruleset.srs?token=private-rule-token"}]`)
		case "/api/v1/rules/geo":
			_, _ = io.WriteString(w, `[{"id":1,"name":"geoip","url":"https://geo.invalid/geoip.db?token=private-geo-token"}]`)
		case "/api/v1/clash/proxies":
			if r.Method == http.MethodGet {
				_, _ = io.WriteString(w, `{"proxies":{"PROXY":{"now":"HK-01"}}}`)
			}
		case "/api/v1/clash/proxies/PROXY":
			if r.Method != http.MethodPut {
				t.Fatalf("expected PUT for selector switch, got %s", r.Method)
			}
			w.WriteHeader(http.StatusNoContent)
		case "/api/v1/nodes/fixture/enabled", "/api/v1/nodes/fixture/preferred":
			body, _ := io.ReadAll(r.Body)
			if r.Method != http.MethodPut || (string(body) != `{"value":false}` && string(body) != `{"value":true}`) {
				t.Error("invalid node toggle request")
			}
			_, _ = w.Write(body)
		default:
			w.WriteHeader(http.StatusNotFound)
			_, _ = io.WriteString(w, `{"error":{"code":"NOT_FOUND","message":"missing"}}`)
		}
	})

	set := NewAckrunServerSet(api, "synthetic-admin")
	connectPolicy := func(policy *model.MCPPolicy) *mcp.ClientSession {
		t.Helper()
		httpServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if policy != nil {
				r = r.WithContext(WithRequestPolicy(r.Context(), *policy))
			}
			mcp.NewStreamableHTTPHandler(func(req *http.Request) *mcp.Server { return set.ForRequest(req) }, &mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true}).ServeHTTP(w, r)
		}))
		t.Cleanup(httpServer.Close)
		client := mcp.NewClient(&mcp.Implementation{Name: "policy-fixture", Version: "1"}, nil)
		session, err := client.Connect(context.Background(), &mcp.StreamableClientTransport{Endpoint: httpServer.URL, MaxRetries: -1}, nil)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = session.Close() })
		return session
	}

	assertSubscriptionsRedacted := func(session *mcp.ClientSession, toolName string, args map[string]any) {
		t.Helper()
		res, err := session.CallTool(context.Background(), &mcp.CallToolParams{
			Name:      toolName,
			Arguments: args,
		})
		if err != nil || res.IsError {
			t.Fatalf("%s failed: err=%v res=%v", toolName, err, res)
		}
		encoded, _ := json.Marshal(res)
		text := string(encoded)
		if !strings.Contains(text, "fixture-sub") {
			t.Fatalf("%s missing subscription metadata: %s", toolName, text)
		}
		if strings.Contains(text, "provider.invalid") || strings.Contains(text, "synthetic-sub-token") {
			t.Fatalf("%s exposed plaintext proxy subscription URL: %s", toolName, text)
		}
	}

	roCompactPolicy := model.MCPPolicy{AccessMode: model.MCPAccessModeReadOnly, ToolProfile: model.MCPToolProfileCompact}
	readOnlyCompact := connectPolicy(&roCompactPolicy)
	roTools, err := readOnlyCompact.ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(roTools.Tools) != 6 {
		t.Fatalf("expected 6 compact read-only tools, got %d", len(roTools.Tools))
	}
	for _, tool := range roTools.Tools {
		if tool.Annotations == nil || !tool.Annotations.ReadOnlyHint {
			t.Fatalf("non-readonly tool advertised in read_only mode: %s", tool.Name)
		}
	}
	diagRes, err := readOnlyCompact.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "ackrun_diagnose",
		Arguments: map[string]any{"log_limit": 10},
	})
	if err != nil || diagRes.IsError {
		t.Fatalf("ackrun_diagnose failed: err=%v isError=%v", err, diagRes)
	}
	diagJSON, _ := json.Marshal(diagRes)
	if strings.Contains(string(diagJSON), "synthetic-secret") || !strings.Contains(string(diagJSON), "HK-01") {
		t.Fatalf("unexpected diagnose payload: %s", diagJSON)
	}
	assertSubscriptionsRedacted(readOnlyCompact, "ackrun_nodes", map[string]any{"section": "subscriptions"})
	ruleSubRes, err := readOnlyCompact.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "ackrun_rules",
		Arguments: map[string]any{"section": "subscriptions"},
	})
	if err != nil || ruleSubRes.IsError {
		t.Fatalf("ackrun_rules subscriptions failed: err=%v res=%v", err, ruleSubRes)
	}
	ruleSubJSON, _ := json.Marshal(ruleSubRes)
	if !strings.Contains(string(ruleSubJSON), "rule-sub") || strings.Contains(string(ruleSubJSON), "rules.invalid") || strings.Contains(string(ruleSubJSON), "private-rule-token") {
		t.Fatalf("rule subscription URL must be redacted while preserving metadata: %s", ruleSubJSON)
	}
	geoRes, err := readOnlyCompact.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "ackrun_rules",
		Arguments: map[string]any{"section": "geo_assets"},
	})
	if err != nil || geoRes.IsError {
		t.Fatalf("ackrun_rules geo_assets failed: err=%v res=%v", err, geoRes)
	}
	geoJSON, _ := json.Marshal(geoRes)
	if !strings.Contains(string(geoJSON), "geoip") || strings.Contains(string(geoJSON), "geo.invalid") || strings.Contains(string(geoJSON), "private-geo-token") {
		t.Fatalf("geo asset URL must be redacted while preserving metadata: %s", geoJSON)
	}
	if _, err := readOnlyCompact.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "ackrun_core_control",
		Arguments: map[string]any{"action": "stop"},
	}); err == nil {
		t.Fatal("read_only session allowed calling write tool")
	}

	// Missing or invalid policies must fail closed to read_only + compact.
	for _, tc := range []struct {
		name   string
		policy *model.MCPPolicy
	}{
		{"missing_context_policy", nil},
		{"empty_policy", &model.MCPPolicy{}},
		{"invalid_policy", &model.MCPPolicy{AccessMode: "invalid", ToolProfile: "invalid"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			session := connectPolicy(tc.policy)
			tools, err := session.ListTools(context.Background(), nil)
			if err != nil {
				t.Fatal(err)
			}
			if len(tools.Tools) != 6 {
				t.Fatalf("expected fail-closed 6 compact read-only tools, got %d", len(tools.Tools))
			}
			for _, tool := range tools.Tools {
				if tool.Annotations == nil || !tool.Annotations.ReadOnlyHint {
					t.Fatalf("fail-closed session exposed write tool: %s", tool.Name)
				}
			}
		})
	}

	ctrlCompactPolicy := model.MCPPolicy{AccessMode: model.MCPAccessModeControl, ToolProfile: model.MCPToolProfileCompact}
	controlCompact := connectPolicy(&ctrlCompactPolicy)
	ctrlTools, err := controlCompact.ListTools(context.Background(), nil)
	if err != nil || len(ctrlTools.Tools) != 10 {
		t.Fatalf("expected 10 compact control tools, got %d err=%v", len(ctrlTools.Tools), err)
	}
	switchRes, err := controlCompact.CallTool(context.Background(), &mcp.CallToolParams{
		Name:      "ackrun_proxy_control",
		Arguments: map[string]any{"action": "select_proxy", "group": "PROXY", "proxy": "HK-02"},
	})
	if err != nil || switchRes.IsError {
		t.Fatalf("select_proxy failed on HTTP 204: err=%v res=%v", err, switchRes)
	}
	switchJSON, _ := json.Marshal(switchRes)
	if !strings.Contains(string(switchJSON), "204") {
		t.Fatalf("expected HTTP 204 status in select_proxy response: %s", switchJSON)
	}
	assertSubscriptionsRedacted(controlCompact, "ackrun_nodes", map[string]any{"section": "subscriptions"})
	for _, blocked := range []struct {
		tool   string
		action string
	}{
		{"ackrun_proxy_control", "create_subscription"},
		{"ackrun_proxy_control", "import_nodes"},
		{"ackrun_rule_manage", "create_rule_subscription"},
		{"ackrun_rule_manage", "update_rule_subscription"},
		{"ackrun_rule_manage", "update_geo_asset"},
	} {
		res, err := controlCompact.CallTool(context.Background(), &mcp.CallToolParams{
			Name:      blocked.tool,
			Arguments: map[string]any{"action": blocked.action},
		})
		if err == nil && !res.IsError {
			t.Fatalf("control compact mode allowed external injection action %s/%s", blocked.tool, blocked.action)
		}
	}
	for _, action := range []string{"set_node_enabled", "set_node_preferred"} {
		args := map[string]any{"action": action, "uid": "fixture"}
		call := &mcp.CallToolParams{Name: "ackrun_proxy_control", Arguments: args}
		result, err := controlCompact.CallTool(context.Background(), call)
		if err != nil || !result.IsError {
			t.Errorf("%s accepted a missing value: %v", action, err)
		}
		for _, value := range []bool{false, true} {
			args["value"] = value
			result, err := controlCompact.CallTool(context.Background(), call)
			if err != nil || result.IsError {
				t.Fatalf("%s failed for explicit %t: %v", action, value, err)
			}
			content, _ := result.StructuredContent.(map[string]any)
			data, _ := content["data"].(map[string]any)
			if data["value"] != value {
				t.Errorf("%s did not preserve explicit %t", action, value)
			}
		}
	}

	roFullPolicy := model.MCPPolicy{AccessMode: model.MCPAccessModeReadOnly, ToolProfile: model.MCPToolProfileFull}
	readOnlyFull := connectPolicy(&roFullPolicy)
	assertSubscriptionsRedacted(readOnlyFull, "ackrun_list_subscriptions", map[string]any{})

	ctrlFullPolicy := model.MCPPolicy{AccessMode: model.MCPAccessModeControl, ToolProfile: model.MCPToolProfileFull}
	controlFull := connectPolicy(&ctrlFullPolicy)
	fullTools, err := controlFull.ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range fullTools.Tools {
		switch tool.Name {
		case "ackrun_share_node", "ackrun_share_node_entry",
			"ackrun_create_subscription", "ackrun_import_nodes",
			"ackrun_create_rule_subscription", "ackrun_update_rule_subscription", "ackrun_update_geo_asset",
			"ackrun_create_node_entry", "ackrun_update_node_entry", "ackrun_delete_node_entry",
			"ackrun_delete_subscription", "ackrun_install_app_update":
			t.Fatalf("control mode advertised high-risk tool: %s", tool.Name)
		}
	}
	assertSubscriptionsRedacted(controlFull, "ackrun_list_subscriptions", map[string]any{})
	config := map[string]any{"name": "renamed"}
	for _, withURL := range []bool{false, true} {
		if withURL {
			config["url"] = "https://example.invalid/replacement"
		}
		res, err := controlFull.CallTool(context.Background(), &mcp.CallToolParams{
			Name:      "ackrun_update_subscription",
			Arguments: map[string]any{"id": 1, "config": config},
		})
		if err != nil || res.IsError != withURL {
			t.Fatalf("control update withURL=%t returned unexpected result, err=%v", withURL, err)
		}
	}

	fullFullPolicy := model.MCPPolicy{AccessMode: model.MCPAccessModeFull, ToolProfile: model.MCPToolProfileFull}
	fullSession := connectPolicy(&fullFullPolicy)
	allTools, err := fullSession.ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	hasCreateNodeEntry := false
	hasUpdateNodeEntry := false
	fullOnlyRequired := map[string]bool{
		"ackrun_create_subscription":      false,
		"ackrun_import_nodes":             false,
		"ackrun_create_rule_subscription": false,
		"ackrun_update_rule_subscription": false,
		"ackrun_update_geo_asset":         false,
	}
	for _, tool := range allTools.Tools {
		if tool.Name == "ackrun_create_node_entry" {
			hasCreateNodeEntry = true
		}
		if tool.Name == "ackrun_update_node_entry" {
			hasUpdateNodeEntry = true
		}
		if _, ok := fullOnlyRequired[tool.Name]; ok {
			fullOnlyRequired[tool.Name] = true
		}
	}
	if !hasCreateNodeEntry || !hasUpdateNodeEntry {
		t.Fatalf("full mode must expose node entry create/update tools: create=%t update=%t", hasCreateNodeEntry, hasUpdateNodeEntry)
	}
	for name, seen := range fullOnlyRequired {
		if !seen {
			t.Fatalf("full mode missing expected tool %s", name)
		}
	}
}
