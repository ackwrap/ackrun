package service

import (
	"errors"
	"testing"
	"time"
)

type delayRuntimeFixture struct {
	embeddedInstanceFixture
	embeddedRuntimeOps
	probe coreDelayProbe
}

func (f delayRuntimeFixture) probeOutboundDelay(tag, testURL string) (int, error) {
	return f.probe(tag, testURL)
}

func TestEmbeddedProbeDiscardsReplacedInstanceResult(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	core := &SingboxService{
		coreStartedAt: time.Now(),
		embeddedRun: &embeddedRun{instance: delayRuntimeFixture{probe: func(string, string) (int, error) {
			close(started)
			<-release
			return 42, nil
		}}},
	}
	result := make(chan error, 1)
	go func() {
		_, err := core.ProbeOutboundDelay("sample", coreDefaultProbeURL)
		result <- err
	}()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("core probe did not start")
	}
	core.mu.Lock()
	core.embeddedRun = &embeddedRun{instance: embeddedInstanceFixture{}}
	core.mu.Unlock()
	close(release)
	select {
	case err := <-result:
		if !errors.Is(err, ErrCoreNotReady) {
			t.Fatalf("replaced instance returned %v; want not ready", err)
		}
	case <-time.After(time.Second):
		t.Fatal("core probe did not finish")
	}
}
