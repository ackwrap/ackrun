//go:build with_ai

package service

import (
	"context"
	"crypto/rand"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/ai/gateway"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
)

func validPriceFields(fields []string) bool {
	if len(fields) > 4 {
		return false
	}
	for _, key := range fields {
		switch key {
		case "input", "output", "cache_read", "cache_write":
		default:
			return false
		}
	}
	return true
}
func sameSpecRates(a, b model.AIModelSpec) bool {
	return a.InputPrice == b.InputPrice && a.OutputPrice == b.OutputPrice && a.CacheReadPrice == b.CacheReadPrice && a.CacheWritePrice == b.CacheWritePrice && slices.Equal(a.PriceFields, b.PriceFields)
}
func preparePrices(p, old *model.AIProvider) bool {
	if !validPriceFields(p.PriceFields) {
		return false
	}
	now := time.Now().UnixMilli()
	p.PriceUpdatedAt = now
	if old != nil && p.InputPrice == old.InputPrice && p.OutputPrice == old.OutputPrice && p.CacheReadPrice == old.CacheReadPrice && p.CacheWritePrice == old.CacheWritePrice && slices.Equal(p.PriceFields, old.PriceFields) {
		p.PriceUpdatedAt = old.PriceUpdatedAt
	}
	for i, s := range p.ModelCatalog {
		if !validPriceFields(s.PriceFields) || s.InputPrice < 0 || s.OutputPrice < 0 || s.CacheReadPrice < 0 || s.CacheWritePrice < 0 || s.InputPrice > 1e6 || s.OutputPrice > 1e6 || s.CacheReadPrice > 1e6 || s.CacheWritePrice > 1e6 {
			return false
		}
		p.ModelCatalog[i].PriceUpdatedAt = now
		if old != nil {
			for _, prior := range old.ModelCatalog {
				if prior.ID == s.ID && sameSpecRates(prior, s) {
					p.ModelCatalog[i].PriceUpdatedAt = prior.PriceUpdatedAt
					break
				}
			}
		}
	}
	return true
}

func supportsDeferredAccountSetup(p model.AIProvider) bool {
	base := strings.ToLower(strings.TrimSpace(p.BaseURL))
	return strings.Contains(base, ".amazonaws.com") ||
		strings.Contains(base, ".api.aws") ||
		strings.Contains(base, "aiplatform.googleapis.com") ||
		strings.Contains(base, "api.githubcopilot.com") ||
		base == "https://api.openai.com/v1" ||
		base == "https://api.anthropic.com/v1" ||
		base == "https://generativelanguage.googleapis.com/v1beta"
}

func (a *AIGateway) saveProvider(w *model.AIWorkspace, p model.AIProvider, old *model.AIProvider, edit model.AIEdit) string {
	// A provider edit must never replace the list sent back by account management.
	p.Accounts = nil
	p.HasKey = false
	p.PreferredAccount = ""
	p.RequiresAccount = false
	if old != nil {
		p.PreferredAccount = old.PreferredAccount
		p.RequiresAccount = old.RequiresAccount
		if old.HasKey && (old.BaseURL != p.BaseURL || old.Protocol != p.Protocol) {
			if len(old.Accounts) != 1 || edit.APIKey == "" || old.Accounts[0].Kind != "api_key" {
				return "AI_NEW_KEY"
			}
		}
	}
	var account *model.AIAccount
	var encrypted, nonce []byte
	remove := ""
	if edit.ClearKey || edit.APIKey != "" {
		if old != nil && len(old.Accounts) > 1 {
			return "AI_ACCOUNT_CHANGED"
		}
		c := model.AIAccount{ID: "acct-" + rand.Text(), Name: "Default", Kind: "api_key", Enabled: true}
		if old != nil && len(old.Accounts) == 1 {
			c = old.Accounts[0]
			if c.Kind != "api_key" {
				return "AI_ACCOUNT_CHANGED"
			}
		}
		if edit.ClearKey {
			if edit.APIKey != "" || old == nil || !old.HasKey {
				return "AI_INVALID"
			}
			remove = c.ID
			p.PreferredAccount = ""
			p.RequiresAccount = true
		} else {
			if !aiName(edit.APIKey, 8192) || !gateway.ValidProvider(p.BaseURL, p.Protocol, edit.APIKey, 0) {
				return "AI_INVALID"
			}
			cipher, err := a.cipherForAI(w)
			if err != nil {
				return "AI_SECRET"
			}
			encrypted, nonce, err = cipher.encrypt(c.ID, accountField(p, c.ID), []byte(edit.APIKey))
			if err != nil {
				return "AI_SECRET"
			}
			c.Revision++
			c.ExpiresAt = 0
			account = &c
			p.PreferredAccount = c.ID
			p.RequiresAccount = true
		}
	}
	if isOpenRouter(p) || supportsDeferredAccountSetup(p) {
		p.RequiresAccount = true
	}
	if !gateway.ValidProviderConfig(p, 0) {
		return "AI_INVALID"
	}
	if err := a.db.SaveAIProviderAccount(p, account, encrypted, nonce, remove); err != nil {
		return "AI_STORE"
	}
	delete(a.pools, p.ID)
	if a.authorization != nil && a.authorization.providerID == p.ID && (!isOpenRouter(p) || !p.Enabled) {
		a.cancelAuthorization()
	}
	return ""
}

func accountField(p model.AIProvider, id string) string {
	// A migrated credential keeps its original encryption context.
	field := p.Protocol + "|" + p.BaseURL
	if id != p.ID {
		field = p.ID + "|" + field
	}
	return field
}

func (a *AIGateway) accountKey(w *model.AIWorkspace, p model.AIProvider, id string) (string, string) {
	cipher, err := a.cipherForAI(w)
	if err != nil {
		return "", "AI_SECRET"
	}
	data, nonce, err := a.db.AIAccountSecret(p.ID, id)
	if err != nil || len(nonce) != cipher.aead.NonceSize() {
		return "", "AI_SECRET"
	}
	plain, err := cipher.decrypt(id, accountField(p, id), data, nonce)
	if err != nil {
		return "", "AI_SECRET"
	}
	defer clearBytes(plain)
	return string(plain), ""
}

func (a *AIGateway) accountsFor(w *model.AIWorkspace, p model.AIProvider, newID, newKey string) ([]gateway.Account, string) {
	if !p.RequiresAccount && len(p.Accounts) == 0 {
		if !gateway.ValidProvider(p.BaseURL, p.Protocol, "", 0) {
			return nil, "AI_ACCOUNT_UNAVAILABLE"
		}
		return []gateway.Account{{}}, ""
	}
	accounts := make([]gateway.Account, 0, len(p.Accounts))
	now := time.Now().UnixMilli()
	for _, account := range p.Accounts {
		if !account.Enabled || account.ExpiresAt > 0 && account.ExpiresAt <= now {
			continue
		}
		key := newKey
		if account.ID != newID || newKey == "" {
			var code string
			key, code = a.accountKey(w, p, account.ID)
			if code != "" {
				return nil, code
			}
		}
		if !gateway.ValidProviderAccount(p.BaseURL, p.Protocol, account.Kind, key, 0) {
			return nil, "AI_INVALID"
		}
		c := gateway.Account{ID: account.ID, Name: account.Name, Kind: account.Kind, Key: key, ExpiresAt: account.ExpiresAt, Revision: account.Revision}
		if account.ID == p.PreferredAccount {
			accounts = slices.Insert(accounts, 0, c)
		} else {
			accounts = append(accounts, c)
		}
	}
	return accounts, ""
}

func (a *AIGateway) providerEntry(w *model.AIWorkspace, p model.AIProvider) (gateway.Entry, string) {
	pool := a.pools[p.ID]
	if pool == nil {
		accounts, code := a.accountsFor(w, p, "", "")
		if code != "" {
			return gateway.Entry{}, code
		}
		pool = &gateway.AccountPool{}
		pool.Replace(accounts)
		if a.pools != nil {
			a.pools[p.ID] = pool
		}
	}
	return gateway.Entry{Provider: p, Accounts: pool, Transport: a.network.provider(p.ID)}, ""
}

func hasAvailableAccount(p gateway.Plan) bool {
	for _, e := range p.AllLeafEntries() {
		if _, ok := e.SelectAccount(time.Now()); ok {
			return true
		}
	}
	return false
}

func validateAccountName(p model.AIProvider, name, id string) string {
	if !aiName(name, 96) {
		return "AI_INVALID"
	}
	if id == "" && len(p.Accounts) >= 32 {
		return "AI_ACCOUNT_LIMIT"
	}
	for _, existing := range p.Accounts {
		if existing.ID != id && strings.EqualFold(existing.Name, name) {
			return "AI_DUPLICATE"
		}
	}
	return ""
}

// Import in the same transaction as the provider. Repeated imports must not
// create a second account or undo a user's choice to disable an existing one.
func (a *AIGateway) importLocalAccount(w *model.AIWorkspace, edit model.AIEdit) string {
	in := edit.Provider
	base := strings.TrimRight(strings.TrimSpace(in.BaseURL), "/")
	kind := edit.Account.Kind
	switch kind {
	case gateway.AccountKindCLICodex, gateway.AccountKindCLIClaude, gateway.AccountKindCLICopilot, gateway.AccountKindAPIKey:
	default:
		return "AI_INVALID"
	}
	key, ok := gateway.NormalizeAccountCredential(kind, edit.APIKey)
	if !ok || key == "" || !gateway.ValidProviderAccount(base, in.Protocol, kind, key, 0) ||
		!aiName(in.Name, 96) || !aiName(edit.Account.Name, 96) || len(in.Models) > 128 {
		return "AI_INVALID"
	}
	if edit.Account.ExpiresAt > 0 && edit.Account.ExpiresAt <= time.Now().UnixMilli() {
		return "AI_AUTH_EXPIRED"
	}
	var p *model.AIProvider
	for i := range w.Providers {
		candidate := &w.Providers[i]
		if candidate.Protocol == in.Protocol && candidate.BaseURL == base {
			p = candidate
			break
		}
	}
	if p == nil {
		name := in.Name
		for n := 2; slices.ContainsFunc(w.Providers, func(other model.AIProvider) bool { return strings.EqualFold(other.Name, name) }); n++ {
			name = fmt.Sprintf("%s %d", in.Name, n)
		}
		if !aiName(name, 96) {
			return "AI_INVALID"
		}
		p = &model.AIProvider{ID: "p-" + rand.Text(), Name: name, Protocol: in.Protocol, BaseURL: base, Enabled: true}
		w.Providers = append(w.Providers, *p)
		p = &w.Providers[len(w.Providers)-1]
	}
	account := model.AIAccount{Name: edit.Account.Name, Kind: kind, Enabled: true, ExpiresAt: edit.Account.ExpiresAt}
	for _, old := range p.Accounts {
		if old.Kind != kind {
			continue
		}
		saved, code := a.accountKey(w, *p, old.ID)
		if code != "" {
			return code
		}
		if saved == key {
			account = old
			account.ExpiresAt = edit.Account.ExpiresAt
			break
		}
	}
	for n := 2; validateAccountName(*p, account.Name, account.ID) == "AI_DUPLICATE"; n++ {
		account.Name = fmt.Sprintf("%s %d", edit.Account.Name, n)
	}
	before := len(p.Models)
	for _, id := range in.Models {
		if len(p.Models) < 128 && aiName(id, 256) && !slices.Contains(p.Models, id) {
			p.Models = append(p.Models, id)
		}
	}
	if account.ID != "" && len(p.Models) == before && slices.Contains(p.Accounts, account) {
		return ""
	}
	return a.editAccount(w, model.AIEdit{Action: "account_save", ID: p.ID, Account: account, APIKey: key}, kind)
}

// Caller holds a.mu. All metadata except the requested fields is taken from the store.
func (a *AIGateway) editAccount(w *model.AIWorkspace, edit model.AIEdit, kind string) string {
	if edit.Action != "account_save" && edit.APIKey != "" {
		return "AI_INVALID"
	}
	original := aiProvider(w, edit.ID)
	if original == nil {
		return "AI_CHANGED"
	}
	p := *original
	p.Accounts = slices.Clone(p.Accounts)
	in := edit.Account
	idx := slices.IndexFunc(p.Accounts, func(c model.AIAccount) bool { return c.ID == in.ID })
	var c model.AIAccount
	if in.ID != "" {
		if idx < 0 || in.Revision != p.Accounts[idx].Revision {
			return "AI_ACCOUNT_CHANGED"
		}
		c = p.Accounts[idx]
	} else if edit.Action != "account_save" {
		return "AI_INVALID"
	}
	var write *model.AIAccount
	var remove string
	var encrypted, nonce []byte
	switch edit.Action {
	case "account_delete":
		remove = c.ID
		p.Accounts = slices.Delete(p.Accounts, idx, idx+1)
		if remove == p.PreferredAccount {
			p.PreferredAccount = ""
		}
	case "account_prefer":
		if !c.Enabled || c.ExpiresAt > 0 && c.ExpiresAt <= time.Now().UnixMilli() {
			return "AI_ACCOUNT_UNAVAILABLE"
		}
		p.PreferredAccount = c.ID
	case "account_save":
		c.Name = strings.TrimSpace(in.Name)
		if code := validateAccountName(p, c.Name, c.ID); code != "" {
			return code
		}
		if idx < 0 {
			if edit.APIKey == "" {
				return "AI_INVALID"
			}
			c.ID = "acct-" + rand.Text()
			c.Kind = kind
			c.Enabled = true
		} else {
			c.Enabled = in.Enabled
		}
		if edit.APIKey != "" {
			if c.Kind != kind {
				return "AI_INVALID"
			}
			normalized, ok := gateway.NormalizeAccountCredential(c.Kind, edit.APIKey)
			if !ok || !gateway.ValidProviderAccount(p.BaseURL, p.Protocol, c.Kind, normalized, 0) {
				return "AI_INVALID"
			}
			edit.APIKey = normalized
			cipher, err := a.cipherForAI(w)
			if err != nil {
				return "AI_SECRET"
			}
			encrypted, nonce, err = cipher.encrypt(c.ID, accountField(p, c.ID), []byte(normalized))
			if err != nil {
				return "AI_SECRET"
			}
			if in.ExpiresAt > 0 {
				c.ExpiresAt = in.ExpiresAt
			} else {
				c.ExpiresAt = 0
			}
		}
		c.Revision++
		write = &c
		if idx < 0 {
			p.Accounts = append(p.Accounts, c)
		} else {
			p.Accounts[idx] = c
		}
	default:
		return "AI_INVALID"
	}
	p.RequiresAccount = true
	if p.PreferredAccount == "" && len(p.Accounts) > 0 {
		p.PreferredAccount = p.Accounts[0].ID
	}
	// Build the complete live snapshot before committing the edit. Never silently
	// substitute an anonymous request when the last credential was removed.
	pool := a.pools[p.ID]
	var next []gateway.Account
	if pool != nil {
		var code string
		next, code = a.accountsFor(w, p, c.ID, edit.APIKey)
		if code != "" {
			return code
		}
	}
	if err := a.db.SaveAIProviderAccount(p, write, encrypted, nonce, remove); err != nil {
		return "AI_STORE"
	}
	if pool != nil {
		pool.Replace(next)
	}
	if f := a.authorization; f != nil && f.providerID == p.ID && f.account.ID == c.ID && edit.Action != "account_prefer" {
		a.cancelAuthorization()
	}
	logging.Info("ai.account.change", "Updated provider accounts (%s)", edit.Action)
	a.emit("ai.provider", map[string]any{"action": edit.Action, "id": p.ID})
	return ""
}

type quotaTask struct {
	provider model.AIProvider
	account  model.AIAccount
}

func (a *AIGateway) Quotas(ctx context.Context) (model.AIQuotas, string) {
	a.mu.Lock()
	if a.closed {
		a.mu.Unlock()
		return model.AIQuotas{}, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	a.mu.Unlock()
	if err != nil {
		return model.AIQuotas{}, "AI_STORE"
	}
	var tasks []quotaTask
	for _, p := range w.Providers {
		if !p.Enabled {
			continue
		}
		if len(p.Accounts) == 0 {
			tasks = append(tasks, quotaTask{provider: p})
		}
		for _, c := range p.Accounts {
			tasks = append(tasks, quotaTask{provider: p, account: c})
		}
	}
	results := make([]model.AIProviderQuota, len(tasks))
	work := make(chan int, len(tasks))
	for i := range tasks {
		work <- i
	}
	close(work)
	var wg sync.WaitGroup
	for range min(len(tasks), 4) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range work {
				if ctx.Err() != nil {
					return
				}
				results[i] = a.readAccountQuota(ctx, tasks[i])
			}
		}()
	}
	wg.Wait()
	if ctx.Err() != nil {
		return model.AIQuotas{}, "AI_UNAVAILABLE"
	}
	rows, code := a.currentQuotaResults(results)
	if code != "" {
		return model.AIQuotas{}, code
	}
	a.emit("ai.quota", map[string]any{"count": len(rows)})
	return model.AIQuotas{Providers: rows}, ""
}

// A key may have changed while another account was still being queried.
// Check one fresh workspace snapshot before returning any balances.
func (a *AIGateway) currentQuotaResults(rows []model.AIProviderQuota) ([]model.AIProviderQuota, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return nil, "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		return nil, "AI_STORE"
	}
	current := rows[:0]
	for _, row := range rows {
		p := aiProvider(w, row.ProviderID)
		if p == nil || !p.Enabled {
			continue
		}
		row.ProviderName = p.Name
		if row.AccountID == "" {
			if len(p.Accounts) == 0 {
				current = append(current, row)
			}
			continue
		}
		for _, account := range p.Accounts {
			if account.ID != row.AccountID {
				continue
			}
			if account.Revision != row.AccountRevision {
				row = model.AIProviderQuota{
					ProviderID: p.ID, ProviderName: p.Name,
					AccountID: account.ID, AccountName: account.Name, AccountRevision: account.Revision,
					Error: "AI_ACCOUNT_CHANGED",
				}
			}
			current = append(current, row)
			break
		}
	}
	a.quotaCache = slices.Clone(current)
	a.scheduleQuotaLocked(w)
	if a.active != nil {
		a.active.SetQuotaSnapshots(a.quotaCache)
	}
	return current, ""
}

func (a *AIGateway) readAccountQuota(ctx context.Context, t quotaTask) model.AIProviderQuota {
	p, c := t.provider, t.account
	q := model.AIProviderQuota{ProviderID: p.ID, ProviderName: p.Name, AccountID: c.ID, AccountName: c.Name, AccountRevision: c.Revision, ExpiresAt: c.ExpiresAt, CheckedAt: time.Now().UnixMilli()}
	if c.ID == "" {
		if p.RequiresAccount {
			q.Error = "AI_ACCOUNT_UNAVAILABLE"
		}
		return q
	}
	if !c.Enabled {
		q.Error = "AI_ACCOUNT_DISABLED"
		return q
	}
	if c.ExpiresAt > 0 && c.ExpiresAt <= q.CheckedAt {
		q.Error = "AI_ACCOUNT_EXPIRED"
		return q
	}
	a.mu.Lock()
	key, code := a.currentQuotaKey(t)
	a.mu.Unlock()
	if code != "" {
		q.Error = code
		return q
	}
	fetched := gateway.FetchProviderQuota(ctx, gateway.Entry{Provider: p, Key: key, Transport: a.network.provider(p.ID)})
	fetched.AccountID = c.ID
	fetched.AccountRevision = c.Revision
	fetched.AccountName = c.Name
	fetched.CheckedAt = time.Now().UnixMilli()
	if fetched.ExpiresAt == 0 {
		fetched.ExpiresAt = c.ExpiresAt
	}
	if fetched.ExpiresAt != c.ExpiresAt {
		a.mu.Lock()
		if a.rememberExpiry(t, fetched.ExpiresAt) {
			fetched.AccountRevision++
		}
		a.mu.Unlock()
	}
	return fetched
}

// A queued check cannot use an account that was disabled or replaced.
func (a *AIGateway) currentQuotaKey(t quotaTask) (string, string) {
	if a.closed {
		return "", "AI_UNAVAILABLE"
	}
	w, err := a.workspace()
	if err != nil {
		return "", "AI_STORE"
	}
	p := aiProvider(w, t.provider.ID)
	if p == nil || !p.Enabled || p.BaseURL != t.provider.BaseURL || p.Protocol != t.provider.Protocol || !slices.Contains(p.Accounts, t.account) {
		return "", "AI_ACCOUNT_CHANGED"
	}
	return a.accountKey(w, *p, t.account.ID)
}

func (a *AIGateway) rememberExpiry(t quotaTask, expires int64) bool {
	if a.closed {
		return false
	}
	w, err := a.workspace()
	if err != nil {
		return false
	}
	p := aiProvider(w, t.provider.ID)
	if p == nil || !p.Enabled {
		return false
	}
	i := slices.Index(p.Accounts, t.account)
	if i < 0 {
		return false
	}
	p.Accounts[i].ExpiresAt = expires
	p.Accounts[i].Revision++
	items, code := a.accountsFor(w, *p, "", "")
	if code != "" || a.db.SaveAIProviderAccount(*p, &p.Accounts[i], nil, nil, "") != nil {
		logging.Error("ai.account.expiry", "Could not save provider account expiration")
		return false
	}
	if f := a.authorization; f != nil && f.providerID == p.ID && f.account.ID == t.account.ID {
		a.cancelAuthorization()
	}
	if pool := a.pools[p.ID]; pool != nil {
		pool.Replace(items)
	}
	return true
}
