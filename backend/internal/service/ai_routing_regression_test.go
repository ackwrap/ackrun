//go:build with_ai

package service

import (
	"fmt"
	"testing"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestAIRouteBatchAndClientPreview(t *testing.T) {
	svc, db := newWorkbenchFixture(t)
	w := svc.Status().Workspace
	for _, p := range w.Providers {
		for i := range 20 {
			p.Models = append(p.Models, fmt.Sprintf("shared-%d", i))
		}
		if err := db.SaveAIProvider(p, nil, nil); err != nil {
			t.Fatal(err)
		}
	}
	for range 2 {
		if code := svc.Edit(model.AIEdit{Action: "route_auto_group"}); code != "" {
			t.Fatal(code)
		}
		if got := len(svc.Status().Workspace.Routes); got != 21 {
			t.Fatalf("created %d of 21", got)
		}
	}
	if code := svc.Edit(model.AIEdit{Action: "client_binding", ClientBinding: model.AIClientBinding{Enabled: true, Client: "codex", Source: "second", Model: "same"}}); code != "" {
		t.Fatal(code)
	}
	for src, want := range map[string]string{"": "second", "first": "first"} {
		out, code := svc.Preview(model.AIEdit{Action: "route_simulate", Simulation: &model.AIRouteSimulationRequest{Client: "codex", Source: src}})
		if code != "" || out["simulation"].(model.AIRouteSimulationResult).Candidates[0].ProviderID != want {
			t.Fatal("incorrect simulated source", code)
		}
	}
}

func TestAIClassifierDailyCostAfterRestart(t *testing.T) {
	_, db := newWorkbenchFixture(t)
	for _, path := range []string{"/internal/intent", "/v1/messages"} {
		if err := db.RecordAI(model.AIRequest{Path: path, Status: 200, Time: time.Now().UnixMilli(), KeyID: "test", Cost: 0.25, Priced: true}, 30); err != nil {
			t.Fatal(err)
		}
	}
	keys := []model.AIGatewayKey{{ID: "test"}}
	if err := db.AIKeyUsageToday(keys); err != nil || keys[0].TodayRequests != 1 || keys[0].TodayCost != 0.5 {
		t.Fatal("reconstructed counters differ", err)
	}
}
