//go:build linux && !android

package service

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
)

const (
	openWrtReleasePath = "/etc/openwrt_release"
	openWrtUCIPath     = "/sbin/uci"
	dnsmasqInitPath    = "/etc/init.d/dnsmasq"
	dnsmasqCommandTime = 15 * time.Second
)

type dnsmasqCommandRunner func(stdin, path string, args ...string) ([]byte, error)

type openWrtDNSMasqLifecycle struct {
	statePath   string
	releasePath string
	uciPath     string
	initPath    string
	run         dnsmasqCommandRunner
}

func platformSupportsDNSMasqTakeover() bool {
	_, err := os.Stat(openWrtReleasePath)
	return err == nil
}

func newPlatformDNSMasqLifecycle(p *paths.Paths) dnsmasqLifecycle {
	if p == nil {
		return noopDNSMasqLifecycle{}
	}
	return &openWrtDNSMasqLifecycle{
		statePath:   p.DNSMasqTakeoverStatePath(),
		releasePath: openWrtReleasePath,
		uciPath:     openWrtUCIPath,
		initPath:    dnsmasqInitPath,
		run:         runDNSMasqCommand,
	}
}

func runDNSMasqCommand(stdin, path string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), dnsmasqCommandTime)
	defer cancel()
	command := exec.CommandContext(ctx, path, args...)
	if stdin != "" {
		command.Stdin = strings.NewReader(stdin)
	}
	output, err := command.CombinedOutput()
	if ctx.Err() != nil {
		return output, ctx.Err()
	}
	return output, err
}

func (manager *openWrtDNSMasqLifecycle) supported() (bool, error) {
	if _, err := os.Stat(manager.releasePath); os.IsNotExist(err) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	for name, path := range map[string]string{"uci": manager.uciPath, "dnsmasq init": manager.initPath} {
		if info, err := os.Stat(path); err != nil {
			return false, fmt.Errorf("Inspection %s  Failed: %w", name, err)
		} else if info.IsDir() {
			return false, fmt.Errorf("%s  Path invalid", name)
		}
	}
	return true, nil
}

func (manager *openWrtDNSMasqLifecycle) Activate() error {
	supported, err := manager.supported()
	if err != nil || !supported {
		return err
	}
	if output, err := manager.run("", manager.initPath, "enabled"); err != nil {
		return fmt.Errorf("dnsmasq service not enabled: %w", commandFailure(err, output))
	}
	if err := manager.checkPendingChanges(); err != nil {
		return err
	}

	current, err := manager.currentSnapshot()
	if err != nil {
		return err
	}
	state, stateExists, err := readDNSMasqTakeoverState(manager.statePath)
	if err != nil {
		return fmt.Errorf("Could not read the dnsmasq takeover state: %w", err)
	}
	if stateExists {
		switch {
		case dnsmasqSnapshotsEqual(current, state.Managed):
			if err := manager.restart(); err != nil {
				return err
			}
			state.Phase = "active"
			return writeDNSMasqTakeoverState(manager.statePath, state)
		case !dnsmasqSnapshotsEqual(current, state.Original):
			return fmt.Errorf("dnsmasq configuration modified externally during Ackwrap take-over, refused to overwrite")
		}
	} else {
		state = dnsmasqTakeoverState{
			Version:  dnsmasqStateVersion,
			Phase:    "prepared",
			Original: current,
			Managed:  managedDNSMasqSnapshot(current.Section),
		}
		if err := writeDNSMasqTakeoverState(manager.statePath, state); err != nil {
			return fmt.Errorf("Saving dnsmasq original settings failed: %w", err)
		}
	}

	current, err = manager.currentSnapshot()
	if err != nil {
		return manager.rollbackActivation(state, err)
	}
	if !dnsmasqSnapshotsEqual(current, state.Original) {
		return manager.rollbackActivation(state, fmt.Errorf("dnsmasq configuration changes before taking over"))
	}
	if err := manager.applySnapshot(current, state.Managed); err != nil {
		return manager.rollbackActivation(state, fmt.Errorf("Writing to dnsmasq took over settings failed: %w", err))
	}
	current, err = manager.currentSnapshot()
	if err != nil || !dnsmasqSnapshotsEqual(current, state.Managed) {
		if err == nil {
			err = fmt.Errorf("Post-writing configuration does not match")
		}
		return manager.rollbackActivation(state, fmt.Errorf("Could not verify the dnsmasq takeover settings: %w", err))
	}
	if err := manager.restart(); err != nil {
		return manager.rollbackActivation(state, err)
	}
	state.Phase = "active"
	if err := writeDNSMasqTakeoverState(manager.statePath, state); err != nil {
		return manager.rollbackActivation(state, fmt.Errorf("Confirming dnsmasq takeover failed: %w", err))
	}
	logging.Info("dnsmasq.takeover", "OpenWrt dnsmasq forwarded to Ackwrap Local DNS")
	return nil
}

func (manager *openWrtDNSMasqLifecycle) Restore() (bool, error) {
	supported, err := manager.supported()
	if err != nil || !supported {
		return false, err
	}
	state, exists, err := readDNSMasqTakeoverState(manager.statePath)
	if err != nil {
		return false, fmt.Errorf("Could not read the dnsmasq takeover state: %w", err)
	}
	current, err := manager.currentSnapshot()
	if err != nil {
		return false, err
	}
	if !exists {
		managed := managedDNSMasqSnapshot(current.Section)
		if !dnsmasqSnapshotsEqual(current, managed) {
			return false, nil
		}
		fallback := dnsmasqOptionsSnapshot{Section: current.Section}
		rollbackState := dnsmasqTakeoverState{Original: managed, Managed: fallback}
		if err := manager.applySnapshot(current, fallback); err != nil {
			return false, manager.rollbackActivation(rollbackState, fmt.Errorf("Could not clean up a stateless dnsmasq takeover: %w", err))
		}
		restored, readErr := manager.currentSnapshot()
		if readErr != nil {
			return false, manager.rollbackActivation(rollbackState, readErr)
		}
		if !dnsmasqSnapshotsEqual(restored, fallback) {
			return false, manager.rollbackActivation(rollbackState, errors.New("Cleanup dnsmasq configuration does not match"))
		}
		if err := manager.restart(); err != nil {
			return false, manager.rollbackActivation(rollbackState, err)
		}
		logging.Info("dnsmasq.restore", "Ackwrap dnsmasq take over")
		return true, nil
	}
	switch {
	case dnsmasqSnapshotsEqual(current, state.Original):
		if err := manager.restart(); err != nil {
			return false, err
		}
	case dnsmasqSnapshotsEqual(current, state.Managed):
		if err := manager.applySnapshot(current, state.Original); err != nil {
			return false, fmt.Errorf("Could not restore the original dnsmasq settings: %w", err)
		}
		restored, readErr := manager.currentSnapshot()
		if readErr != nil {
			return false, readErr
		}
		if !dnsmasqSnapshotsEqual(restored, state.Original) {
			return false, fmt.Errorf("Resumed dnsmasq configuration does not match")
		}
		if err := manager.restart(); err != nil {
			return false, err
		}
	default:
		return false, fmt.Errorf("dnsmasq configuration modified externally during Ackwrap take-over and refused automatic resumption")
	}
	if err := removeDNSMasqTakeoverState(manager.statePath); err != nil {
		return false, fmt.Errorf("Could not remove the dnsmasq takeover state: %w", err)
	}
	logging.Info("dnsmasq.restore", "OpenWrt dnsmasq original upstream recovered")
	return true, nil
}

func (manager *openWrtDNSMasqLifecycle) verifyTakeover() error {
	state, exists, err := readDNSMasqTakeoverState(manager.statePath)
	if err != nil || !exists || state.Phase != "active" {
		return errors.New("Lack of ready dnsmasq takeover records")
	}
	if !dnsmasqSnapshotsEqual(state.Managed, managedDNSMasqSnapshot(state.Managed.Section)) {
		return errors.New("dnsmasq take-over records do not point to the administered local DNS")
	}
	if err := manager.checkPendingChanges(); err != nil {
		return err
	}
	current, err := manager.currentSnapshot()
	if err != nil || !dnsmasqSnapshotsEqual(current, state.Managed) {
		return errors.New("Current dnsmasq forward configuration is inconsistent with take-over records")
	}
	_, err = manager.run("", manager.initPath, "running")
	return err
}

func (manager *openWrtDNSMasqLifecycle) checkPendingChanges() error {
	if output, err := manager.run("", manager.uciPath, "-q", "changes", "dhcp"); err != nil {
		return fmt.Errorf("Could not inspect pending DHCP changes: %w", commandFailure(err, output))
	} else if strings.TrimSpace(string(output)) != "" {
		return errors.New("DHCP has uncommitted UCI changes. Commit or discard them before starting the core")
	}
	return nil
}

func (manager *openWrtDNSMasqLifecycle) rollbackActivation(state dnsmasqTakeoverState, cause error) error {
	current, err := manager.currentSnapshot()
	if err != nil {
		return errors.Join(cause, fmt.Errorf("Could not read the dnsmasq configuration before rollback: %w", err))
	}
	if !dnsmasqSnapshotsEqual(current, state.Original) {
		if !dnsmasqSnapshotsEqual(current, state.Managed) {
			return errors.Join(cause, fmt.Errorf("The dnsmasq configuration was changed externally and cannot be safely rolled back"))
		}
		if err := manager.applySnapshot(current, state.Original); err != nil {
			return errors.Join(cause, fmt.Errorf("Backscroll dnsmasq configuration failed: %w", err))
		}
	}
	if err := manager.restart(); err != nil {
		return errors.Join(cause, fmt.Errorf("Failed to restart dnsmasq after rolling back: %w", err))
	}
	if err := removeDNSMasqTakeoverState(manager.statePath); err != nil {
		return errors.Join(cause, fmt.Errorf("Could not clean up dnsmasq takeover state: %w", err))
	}
	return cause
}

func (manager *openWrtDNSMasqLifecycle) currentSnapshot() (dnsmasqOptionsSnapshot, error) {
	output, err := manager.run("", manager.uciPath, "-q", "-X", "show", "dhcp")
	if err != nil {
		return dnsmasqOptionsSnapshot{}, fmt.Errorf("Reading DHCP configuration failed: %w", commandFailure(err, output))
	}
	snapshot, err := parseDNSMasqSnapshot(string(output))
	if err != nil {
		return dnsmasqOptionsSnapshot{}, err
	}
	return snapshot, nil
}

func (manager *openWrtDNSMasqLifecycle) applySnapshot(current, target dnsmasqOptionsSnapshot) error {
	deltaDir, err := os.MkdirTemp("/tmp", "ackwrap-uci-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(deltaDir)
	runUCI := func(args ...string) error {
		base := []string{"-q", "-t", deltaDir}
		output, err := manager.run("", manager.uciPath, append(base, args...)...)
		if err != nil {
			return commandFailure(err, output)
		}
		return nil
	}
	serverOption := "dhcp." + target.Section + ".server"
	if current.ServersExist {
		if err := runUCI("delete", serverOption); err != nil {
			return err
		}
	}
	if target.ServersExist {
		for _, server := range target.Servers {
			if err := runUCI("add_list", serverOption+"="+server); err != nil {
				return err
			}
		}
	}
	noResolvOption := "dhcp." + target.Section + ".noresolv"
	if target.NoResolvExists {
		if err := runUCI("set", noResolvOption+"="+target.NoResolv); err != nil {
			return err
		}
	} else if current.NoResolvExists {
		if err := runUCI("delete", noResolvOption); err != nil {
			return err
		}
	}
	return runUCI("commit", "dhcp")
}

func (manager *openWrtDNSMasqLifecycle) restart() error {
	if output, err := manager.run("", manager.initPath, "restart"); err != nil {
		return fmt.Errorf("Could not restart dnsmasq: %w", commandFailure(err, output))
	}
	if output, err := manager.run("", manager.initPath, "running"); err != nil {
		return fmt.Errorf("dnsmasq restart not running: %w", commandFailure(err, output))
	}
	return nil
}

func commandFailure(err error, output []byte) error {
	message := strings.TrimSpace(string(output))
	if message == "" {
		return err
	}
	return fmt.Errorf("%w: %s", err, message)
}
