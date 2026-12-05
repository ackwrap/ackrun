package service

import (
	"os"
	"testing"
)

func TestUnchangedCoreReloadKeepsRunningInstance(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			return embeddedInstanceFixture{}, nil
		},
	})
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	live, started := core.embeddedRun, core.coreStartedAt
	core.SetBeforeStopHook(func() { t.Fatal("unchanged reload tried to stop the running core") })

	reply, err := core.ReloadConfig()
	if err != nil || reply == nil || !reply.Success || core.embeddedRun != live || core.coreStartedAt != started {
		t.Fatalf("unchanged reload replaced the core: response=%+v error=%v", reply, err)
	}
	core.SetBeforeStopHook(nil)
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
}

func TestCoreReloadRepublishesCorruptAppliedSnapshot(t *testing.T) {
	core := newEmbeddedServiceFixture(t, `{"inbounds":[]}`, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			return embeddedInstanceFixture{}, nil
		},
	})
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(core.paths.AppliedCoreConfigPath(), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	live := core.embeddedRun
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	snapshot, err := readAppliedCoreConfig(core.paths)
	if err != nil || snapshot == nil || core.embeddedRun == live {
		t.Fatalf("reload skipped recovery of the applied snapshot: %v", err)
	}
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
}

func TestCoreReloadLoadsReconciledConfigWithSameSelectedFile(t *testing.T) {
	const before = `{"inbounds":[{"type":"mixed","listen_port":17890}]}`
	const next = `{"inbounds":[{"type":"mixed","listen_port":17891}]}`
	core := newEmbeddedServiceFixture(t, before, embeddedCoreFixture{
		newInstance: func([]byte) (EmbeddedCoreInstance, error) {
			return embeddedInstanceFixture{}, nil
		},
	})
	if _, err := core.Start(); err != nil {
		t.Fatal(err)
	}
	applied, err := readAppliedCoreConfig(core.paths)
	if err != nil || applied == nil {
		t.Fatalf("read applied after startup: %v", err)
	}
	// Reconciliation updates only the persisted runtime bytes. The selected
	// file and its base digest stay the same.
	applied.Data = []byte(next)
	if err := writeAppliedCoreConfig(core.paths, applied); err != nil {
		t.Fatal(err)
	}
	live := core.embeddedRun
	if _, err := core.ReloadConfig(); err != nil {
		t.Fatal(err)
	}
	if core.embeddedRun == live || mixedInboundPort(core.embeddedRun.config) != 17891 {
		t.Fatal("reload skipped newer persisted bytes with the same selected file")
	}
	if data, err := os.ReadFile(core.paths.ConfigPath); err != nil || string(data) != before {
		t.Fatalf("reload modified the selected file: %v", err)
	}
	if _, err := core.Shutdown(); err != nil {
		t.Fatal(err)
	}
}
