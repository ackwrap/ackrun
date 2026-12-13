//go:build (linux && !android) || windows || (darwin && !ios)

package service

import (
	"errors"
	"os"
	"testing"

	"github.com/ackwrap/acktier/pkg/client"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAckTierP2PProfileIsolation(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	svc := NewSingboxService(p, nil, nil, nil)
	write := func(path, body string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(p.AckTierStatePath(), "center")
	write(p.AckTierP2PStatePath(), `{}`)
	if svc.AckTierStatus().P2PSaved {
		t.Fatal("a failed first join should not be resumable")
	}
	write(p.AckTierP2PStatePath(), `{"hostname":"fixture","decentralized":{"enabled":true}}`)
	if !svc.AckTierStatus().P2PSaved {
		t.Fatal("missing saved P2P profile")
	}
	for _, request := range []acktier.P2PStart{
		{Init: &client.DecentralizedInitRequest{}},
		{Join: &client.DecentralizedJoinRequest{}},
		{Recovery: &client.DecentralizedRecoveryImportRequest{}},
	} {
		if _, err := svc.StartAckTierP2P(t.Context(), request, "", false); !errors.Is(err, acktier.ErrP2PConflict) {
			t.Fatal("replaced an existing identity without confirmation")
		}
	}
	write(p.AckTierResumePath(), ackTierP2PResume+"\n")
	if err := svc.StopAckTier(); err != nil || !svc.AckTierStatus().P2PSaved {
		t.Fatal("manual stop lost P2P enrollment")
	}
	if resumed, err := svc.resumeAckTierOnce(t.Context()); err != nil || resumed {
		t.Fatal("unexpected resume after manual stop")
	}
	if err := svc.DeleteAckTierP2P(); err != nil || svc.AckTierStatus().P2PSaved {
		t.Fatal("P2P enrollment not removed")
	}
	if raw, err := os.ReadFile(p.AckTierStatePath()); err != nil || string(raw) != "center" {
		t.Fatal("center identity changed")
	}
	write(p.AckTierResumePath(), ackTierP2PResume+"\n")
	if resumed, err := svc.resumeAckTierOnce(t.Context()); resumed || !errors.Is(err, acktier.ErrP2PStart) {
		t.Fatal("missing P2P identity should not fall back to a center")
	}
}
