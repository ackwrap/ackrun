package service

import (
	"context"
	"errors"
	"testing"
	"time"
)

type delayRuntimeFixture struct {
	embeddedInstanceFixture
	embeddedRuntimeOps
	probe      func(context.Context, string, string, time.Duration) (int, error)
	probeGroup func(context.Context, string, string, time.Duration) (map[string]int, error)
}

func (f delayRuntimeFixture) probeProxyDelay(ctx context.Context, tag, testURL string, timeout time.Duration) (int, error) {
	return f.probe(ctx, tag, testURL, timeout)
}

func (f delayRuntimeFixture) probeGroupDelay(ctx context.Context, groupTag, testURL string, timeout time.Duration) (map[string]int, error) {
	if f.probeGroup == nil {
		return nil, nil
	}
	return f.probeGroup(ctx, groupTag, testURL, timeout)
}

func TestEmbeddedProbeDiscardsReplacedInstanceResult(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	core := &SingboxService{
		coreStartedAt: time.Now(),
		embeddedRun: &embeddedRun{instance: delayRuntimeFixture{probe: func(context.Context, string, string, time.Duration) (int, error) {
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

func TestEmbeddedGroupProbeDiscardsReplacedInstanceResult(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	core := &SingboxService{
		coreStartedAt: time.Now(),
		embeddedRun: &embeddedRun{instance: delayRuntimeFixture{probeGroup: func(context.Context, string, string, time.Duration) (map[string]int, error) {
			close(started)
			<-release
			return map[string]int{"node-a": 45}, nil
		}}},
	}
	result := make(chan error, 1)
	go func() {
		_, err := core.ProbeGroupDelay(context.Background(), "HK", coreDefaultProbeURL, 5*time.Second)
		result <- err
	}()
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("group probe did not start")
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
		t.Fatal("group probe did not finish")
	}
}
