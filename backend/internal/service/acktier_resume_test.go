package service

import (
	"errors"
	"os"
	"testing"

	"github.com/ackwrap/ackrun/internal/paths"
)

func TestAckTierManualStopClearsResumeButShutdownPreservesIt(t *testing.T) {
	p := &paths.Paths{DataDir: t.TempDir()}
	path := p.AckTierResumePath()
	const center = "https://mesh.example.test\n"
	if err := os.WriteFile(path, []byte(center), 0o600); err != nil {
		t.Fatal(err)
	}

	svc := NewSingboxService(p, nil, nil, nil)
	if _, err := svc.Shutdown(); err != nil {
		t.Fatal(err)
	}
	if raw, err := os.ReadFile(path); err != nil || string(raw) != center {
		t.Fatalf("shutdown changed mesh startup intent: %q, %v", raw, err)
	}

	svc = NewSingboxService(p, nil, nil, nil)
	if err := svc.StopAckTier(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("manual stop left mesh startup intent: %v", err)
	}
	if resumed, err := svc.resumeAckTierOnce(t.Context()); resumed || err != nil {
		t.Fatalf("unexpected mesh restore after manual stop: %t, %v", resumed, err)
	}
}
