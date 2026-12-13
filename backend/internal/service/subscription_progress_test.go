package service

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestSubscriptionUpdateWithNewURLStartsSync(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.UserAgent() != "fixture-agent" {
			t.Error("expected replacement user agent")
		}
		_, _ = w.Write([]byte("socks5://127.0.0.1:1080#Synthetic"))
	}))
	defer server.Close()
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	svc := NewSubscriptionService(db, nil)
	if _, err := svc.Create(&model.SubscriptionRequest{Name: "missing URL"}); err == nil {
		t.Fatal("creation must require a URL")
	}
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{
		Name: "before", URL: "https://example.invalid/sub", SyncMode: "daily", SyncTime: "03:30:00",
	})
	if err != nil {
		t.Fatal(err)
	}
	agent := "fixture-agent"
	empty := ""
	if _, err := svc.Update(sub.ID, &model.SubscriptionUpdateRequest{Name: "invalid", URL: &empty}); err == nil {
		t.Fatal("explicitly empty URL must fail")
	}
	manual, err := db.EnsureManualSubscription()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Update(manual.ID, &model.SubscriptionUpdateRequest{Name: "invalid", URL: &server.URL}); err == nil {
		t.Fatal("manual imports cannot be converted into a remote subscription")
	}
	item, err := svc.Update(sub.ID, &model.SubscriptionUpdateRequest{
		Name: "after", URL: &server.URL, UserAgent: &agent,
	})
	if err != nil {
		t.Fatal(err)
	}
	if item.URL != server.URL || item.SyncMode != "off" || item.SyncTime != "" {
		t.Fatal("explicit URL should still replace the complete configuration")
	}
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); {
		updated, err := db.GetSubscription(sub.ID)
		if err != nil || updated == nil || updated.SyncStatus == "failed" {
			t.Fatal("could not sync replacement subscription")
		}
		if updated.SyncStatus == "updated" && updated.NodeCount == 1 {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("changing URL did not sync the new source")
}

func TestRunSyncRecoversPersistedSyncingState(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("socks5://user:pass@127.0.0.1:1080#Synthetic"))
	}))
	defer server.Close()

	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	subscription, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "synthetic", URL: server.URL})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.SetSubscriptionSyncState(subscription.ID, "syncing", 0); err != nil {
		t.Fatal(err)
	}

	NewSubscriptionService(db, nil).runSync(subscription.ID)
	updated, err := db.GetSubscription(subscription.ID)
	if err != nil {
		t.Fatal(err)
	}
	if updated.SyncStatus != "updated" || updated.SyncProgress != 100 || updated.NodeCount != 1 {
		t.Fatalf("sync result = status %s progress %.0f nodes %d", updated.SyncStatus, updated.SyncProgress, updated.NodeCount)
	}
}

func TestResetInterruptedSubscriptionSyncs(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	subscription, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "synthetic", URL: "https://example.com/sub"})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.SetSubscriptionSyncState(subscription.ID, "syncing", 30); err != nil {
		t.Fatal(err)
	}
	if err := db.ResetInterruptedSubscriptionSyncs(); err != nil {
		t.Fatal(err)
	}
	updated, err := db.GetSubscription(subscription.ID)
	if err != nil {
		t.Fatal(err)
	}
	if updated.SyncStatus != "failed" || updated.SyncProgress != 0 {
		t.Fatalf("reset state = %s %.0f", updated.SyncStatus, updated.SyncProgress)
	}
}

func TestResetInterruptedRouteRuleSubscriptionSyncs(t *testing.T) {
	db, err := openTestStoreErr(t)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	subscription, err := db.CreateRouteRuleSubscription(&model.RouteRuleSubscriptionRequest{
		Name: "synthetic", URL: "https://example.com/rules.srs", Tag: "synthetic", Format: "binary",
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := db.SetRouteRuleSubscriptionSyncState(subscription.ID, "syncing", 30, ""); err != nil {
		t.Fatal(err)
	}
	if err := db.ResetInterruptedRouteRuleSubscriptionSyncs(); err != nil {
		t.Fatal(err)
	}
	updated, err := db.GetRouteRuleSubscription(subscription.ID)
	if err != nil {
		t.Fatal(err)
	}
	if updated.SyncStatus != "failed" || updated.SyncProgress != 0 || updated.SyncError == "" {
		t.Fatalf("reset state = %s %.0f %q", updated.SyncStatus, updated.SyncProgress, updated.SyncError)
	}
}

func TestSubscriptionRefreshNoticesSameUIDConfigChange(t *testing.T) {
	_, db := geoSourceTestService(t)
	sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: "fixture", URL: "https://example.invalid/sub"})
	if err != nil {
		t.Fatal(err)
	}
	node := model.ParsedNode{Type: "trojan", Name: "fixture", Server: "example.invalid", ServerPort: 443, RawJSON: `{"type":"trojan","tls":{"enabled":true,"insecure":false}}`}
	if err := db.ReplaceSubscriptionNodes(sub.ID, []model.ParsedNode{node}); err != nil {
		t.Fatal(err)
	}
	old, initial, err := db.SubscriptionNodeSnapshot(sub.ID)
	if err != nil {
		t.Fatal(err)
	}
	node.RawJSON = `{"type":"trojan","tls":{"enabled":true,"insecure":true}}`
	if err := db.ReplaceSubscriptionNodes(sub.ID, []model.ParsedNode{node}); err != nil {
		t.Fatal(err)
	}
	current, digest, err := db.SubscriptionNodeSnapshot(sub.ID)
	if err != nil || len(old) != 1 || len(current) != 1 || old[0] != current[0] || initial == digest {
		t.Fatal("stable identity must not suppress changed configuration")
	}
}
