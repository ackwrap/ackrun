//go:build with_ai

package service

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIAccountSelectionAndRevocation(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	svc.pools = make(map[string]*gateway.AccountPool)
	plan, code := svc.resolve(model.AIStart{Source: "first"})
	if code != "" {
		t.Fatal(code)
	}
	current := func(want string, available bool) {
		t.Helper()
		selected, ok := plan.Entries[0].SelectAccount(time.Now())
		if ok != available || selected.AccountName != want || ok && want != "" && selected.Key != "fixture-"+want {
			t.Fatal("unexpected account selection")
		}
	}
	edit := func(action string, c model.AIAccount, key string) {
		t.Helper()
		if code := svc.Edit(model.AIEdit{Action: action, ID: "first", Account: c, APIKey: key}); code != "" {
			t.Fatal(code)
		}
	}
	current("", true)
	edit("account_save", model.AIAccount{Name: "one"}, "fixture-one")
	edit("account_save", model.AIAccount{Name: "two"}, "fixture-two")
	state := svc.Status()
	raw, err := json.Marshal(state)
	if err != nil || strings.Contains(string(raw), "fixture-") {
		t.Fatal("unexpected credential in status")
	}
	accounts := aiProvider(state.Workspace, "first").Accounts
	if len(accounts) != 2 {
		t.Fatal("expected two accounts")
	}
	current("one", true)
	edit("account_prefer", accounts[1], "")
	current("two", true)
	accounts[1].Enabled = false
	edit("account_save", accounts[1], "")
	current("one", true)
	if code := svc.Edit(model.AIEdit{Action: "account_delete", ID: "first", Account: accounts[1]}); code != "AI_ACCOUNT_CHANGED" {
		t.Fatal("accepted stale edit")
	}
	edit("account_delete", accounts[0], "")
	current("", false)
	remaining := aiProvider(svc.Status().Workspace, "first").Accounts[0]
	remaining.Enabled = true
	edit("account_save", remaining, "")
	current("two", true)
	edit("account_delete", aiProvider(svc.Status().Workspace, "first").Accounts[0], "")
	current("", false)
	svc.pools = nil
	reloaded, code := svc.resolve(model.AIStart{Source: "first"})
	if code != "" || hasAvailableAccount(reloaded) {
		t.Fatal("revoked provider allowed anonymous access after reload")
	}
}

func TestAIAccountImport(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	edit := model.AIEdit{
		Action: "account_import",
		Provider: model.AIProvider{
			Name: "Fixture", Protocol: "openai", BaseURL: "https://fixture.invalid/v1",
			Models: []string{"one", "one"},
		},
		Account: model.AIAccount{Name: "OpenCode", Kind: "api_key"},
		APIKey:  "fixture-secret",
	}
	edit.Account.ExpiresAt = 1
	if code := svc.Edit(edit); code != "AI_AUTH_EXPIRED" || len(svc.Status().Workspace.Providers) != 2 {
		t.Fatal("expired import created a provider", code)
	}
	edit.Account.ExpiresAt = 0
	importOnce := func() model.AIProvider {
		t.Helper()
		if code := svc.Edit(edit); code != "" {
			t.Fatal(code)
		}
		w := svc.Status().Workspace
		if len(w.Providers) != 3 {
			t.Fatal("unexpected provider count")
		}
		for _, p := range w.Providers {
			if p.BaseURL == edit.Provider.BaseURL {
				if len(p.Accounts) == 0 || !p.HasKey || !p.Enabled || !p.RequiresAccount {
					t.Fatal("incomplete provider")
				}
				return p
			}
		}
		t.Fatal("no imported provider")
		return model.AIProvider{}
	}
	p := importOnce()
	if len(p.Models) != 1 || len(p.Accounts) != 1 {
		t.Fatal("bad initial import")
	}
	first := p.Accounts[0]
	if again := importOnce(); len(again.Accounts) != 1 || again.Accounts[0] != first {
		t.Fatal("identical import was not idempotent")
	}
	first.Enabled = false
	if code := svc.Edit(model.AIEdit{Action: "account_save", ID: p.ID, Account: first}); code != "" {
		t.Fatal(code)
	}
	edit.Provider.Models = []string{"two"}
	if again := importOnce(); len(again.Models) != 2 || len(again.Accounts) != 1 || again.Accounts[0].Enabled {
		t.Fatal("reimport did not preserve the disabled account")
	}
	edit.APIKey = "fixture-different"
	if again := importOnce(); len(again.Accounts) != 2 || again.Accounts[0].Name == again.Accounts[1].Name {
		t.Fatal("different credentials must not overwrite each other")
	}
}

func TestAIAccountAuthorizationCancel(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	ctx := context.Background()
	in := model.AIAuthorization{Action: "begin", ProviderID: "first", Name: "fixture"}
	if _, code := svc.Authorize(ctx, in); code != "AI_INVALID" {
		t.Fatal("accepted arbitrary endpoint")
	}
	p := model.AIProvider{Name: "official", Protocol: "openai", BaseURL: "https://openrouter.ai/api/v1", Enabled: true}
	if code := svc.Edit(model.AIEdit{Action: "provider", Provider: p}); code != "" {
		t.Fatal(code)
	}
	for _, provider := range svc.Status().Workspace.Providers {
		if provider.Name == p.Name {
			in.ProviderID = provider.ID
		}
	}
	result, code := svc.Authorize(ctx, in)
	if code != "" || !strings.HasPrefix(result["url"].(string), "https://openrouter.ai/auth?") || strings.Contains(result["url"].(string), svc.authorization.verifier) {
		t.Fatal("unexpected authorization challenge")
	}
	id := result["flow_id"].(string)
	if _, code = svc.Authorize(ctx, model.AIAuthorization{Action: "cancel", FlowID: id}); code != "" || svc.authorization != nil {
		t.Fatal("flow not cancelled")
	}
	if _, code = svc.Authorize(ctx, model.AIAuthorization{Action: "complete", FlowID: id, Code: "fixture"}); code != "AI_AUTH_EXPIRED" {
		t.Fatal("cancelled flow accepted")
	}
}

func TestAIReauthorizationUsesSavedAccountState(t *testing.T) {
	svc, _ := newWorkbenchFixture(t)
	ctx := context.Background()
	p := model.AIProvider{ID: "first", Name: "official", Protocol: "openai", BaseURL: "https://openrouter.ai/api/v1", Enabled: true}
	if code := svc.Edit(model.AIEdit{Action: "provider", Provider: p}); code != "" {
		t.Fatal(code)
	}
	w := svc.Status().Workspace
	edit := model.AIEdit{Action: "account_save", ID: p.ID, Account: model.AIAccount{Name: "fixture"}, APIKey: "fixture-a"}
	if code := svc.editAccount(w, edit, "openrouter_oauth"); code != "" {
		t.Fatal(code)
	}
	saved := func() model.AIAccount { return aiProvider(svc.Status().Workspace, p.ID).Accounts[0] }
	c := saved()
	c.Enabled = false
	edit.Account, edit.APIKey = c, ""
	if code := svc.Edit(edit); code != "" {
		t.Fatal(code)
	}
	c = saved()
	in := model.AIAuthorization{Action: "begin", ProviderID: p.ID, AccountID: c.ID, Revision: c.Revision}
	if _, code := svc.Authorize(ctx, in); code != "" {
		t.Fatal(code)
	}
	if svc.authorization.account != c {
		t.Fatal("authorization did not preserve saved account")
	}
	edit.Account, edit.APIKey = svc.authorization.account, "fixture-b"
	if code := svc.editAccount(svc.Status().Workspace, edit, "openrouter_oauth"); code != "" {
		t.Fatal(code)
	}
	updated := saved()
	if updated.ID != c.ID || updated.Enabled || updated.Revision <= c.Revision || svc.authorization != nil {
		t.Fatal("renewal changed identity or restored permission")
	}
	if _, code := svc.Authorize(ctx, in); code != "AI_ACCOUNT_CHANGED" {
		t.Fatal("stale authorization accepted")
	}
}

func TestAIHistoryAccountDimensionAndSnapshot(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	rate := 2.0
	saved := 0.00002
	now := time.Now().UnixMilli()
	for _, id := range []string{"a", "ab", ""} {
		rec := model.AIRequest{Time: now, Provider: "fixture", AccountName: "shared", AccountID: id, Status: 200, Metered: true, Priced: true, Cost: 0.0001,
			Billing: &model.AIBilling{Rates: model.AIRates{Input: &rate}, CacheSavings: &saved}}
		if err := db.RecordAI(rec, 30); err != nil {
			t.Fatal(err)
		}
	}
	rate = 10
	h, code := svc.History(7, model.AIHistoryFilter{Dimension: "account", Value: "a"})
	if code != "" || len(h.ByAccount) != 3 || len(h.Recent) != 1 || h.Recent[0].AccountID != "a" || h.Recent[0].Billing == nil || *h.Recent[0].Billing.Rates.Input != 2 || h.Days[0].SavingsKnown != 3 {
		t.Fatal("account history or billing snapshot mismatch")
	}
}
