package application

import (
	"encoding/json"
	"fmt"
	"net/http"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestNodeWritesIsolateSubscriptionsWithSameUID(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	db := f.app.store
	var nodes []model.Node
	var exposures []int64
	for i, name := range []string{"HK Alpha", "JP Beta"} {
		sub, err := db.CreateSubscription(&model.SubscriptionRequest{Name: name, URL: fmt.Sprintf("https://example.invalid/%d", i)})
		if err != nil {
			t.Fatal(err)
		}
		if err := db.UpsertSubscriptionNodes(sub.ID, []model.ParsedNode{{
			Name: name, Type: "socks", Server: "192.0.2.1", ServerPort: 1080,
		}}); err != nil {
			t.Fatal(err)
		}
		page, err := db.ListNodes(model.NodeListRequest{SubscriptionID: sub.ID, Limit: 1})
		if err != nil || len(page.Items) != 1 {
			t.Fatalf("load fixture: %v", err)
		}
		node := page.Items[0]
		nodes = append(nodes, node)
		entry := &model.NodeExposure{
			Name: name, SubscriptionID: sub.ID, NodeUID: node.UID, Enabled: true,
			InboundType: "socks", Listen: "127.0.0.1", ListenPort: 18080 + i,
		}
		if err := db.CreateNodeExposure(entry); err != nil {
			t.Fatal(err)
		}
		exposures = append(exposures, entry.ID)
	}
	a, b := nodes[0], nodes[1]
	if a.UID != b.UID || a.ID == b.ID {
		t.Fatal("expected distinct rows with the same stable UID")
	}
	for _, op := range []string{"batch-delete", "batch-rename", "add-emoji"} {
		body := f.api(http.MethodPost, "/nodes/"+op, map[string]any{"uids": []string{a.UID}}, bridgeAdminToken, http.StatusBadRequest)
		var rejected model.ErrorResponse
		if json.Unmarshal(body, &rejected) != nil || rejected.Error.Code != "NODE_SELECTION_INVALID" {
			t.Fatal("ambiguous selection did not return a client error")
		}
	}
	for _, invalid := range []map[string]any{
		{"ids": []int64{a.ID, b.ID + 100}},
		{"ids": []int64{a.ID, a.ID}},
		{"ids": []int64{a.ID}, "uids": []string{a.UID}},
	} {
		f.api(http.MethodPost, "/nodes/batch-delete", invalid, bridgeAdminToken, http.StatusBadRequest)
	}
	f.api(http.MethodPut, "/nodes/"+a.UID+"/enabled", map[string]any{"value": false}, bridgeAdminToken, http.StatusBadRequest)
	f.api(http.MethodPut, "/nodes/other/enabled", map[string]any{"id": a.ID, "value": false}, bridgeAdminToken, http.StatusBadRequest)
	f.api(http.MethodPut, "/nodes/"+a.UID+"/preferred", map[string]any{"id": a.ID, "value": true}, bridgeAdminToken, http.StatusOK)
	f.api(http.MethodPut, "/nodes/"+a.UID+"/enabled", map[string]any{"id": a.ID, "value": false}, bridgeAdminToken, http.StatusOK)
	f.api(http.MethodPost, "/nodes/batch-rename", map[string]any{
		"ids": []int64{b.ID, a.ID}, "mode": "lines", "names": []string{"JP Second", "HK First"},
	}, bridgeAdminToken, http.StatusOK)
	f.api(http.MethodPost, "/nodes/add-emoji", map[string]any{"ids": []int64{a.ID}}, bridgeAdminToken, http.StatusOK)
	first, err := db.GetNodeByID(a.ID)
	if err != nil || first == nil || first.Enabled || !first.Preferred || first.Name != "🇭🇰 HK First" {
		t.Fatalf("selected node did not receive exact writes: %v", err)
	}
	body := f.api(http.MethodPost, "/nodes/batch-delete", map[string]any{"ids": []int64{a.ID}}, bridgeAdminToken, http.StatusOK)
	var result model.NodeBatchResult
	if json.Unmarshal(body, &result) != nil || result.Success != 1 || result.Failed != 0 {
		t.Fatal("incorrect deletion result")
	}
	left, err := db.ListNodesByUIDs([]string{b.UID})
	if err != nil || len(left) != 1 || left[0].ID != b.ID || left[0].Name != "JP Second" || !left[0].Enabled || left[0].Preferred {
		t.Fatalf("unselected row changed: %v", err)
	}
	for i, node := range nodes {
		sub, err := db.GetSubscription(node.SubscriptionID)
		if err != nil || sub == nil || sub.NodeCount != i {
			t.Fatalf("wrong count for subscription %d: %v", i, err)
		}
		entry, err := db.GetNodeExposure(exposures[i])
		if err != nil || entry == nil || entry.Enabled != (i == 1) {
			t.Fatalf("wrong exposure state for subscription %d: %v", i, err)
		}
	}
}
