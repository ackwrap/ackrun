package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
)

var ErrAckTierHostnameSync = errors.New("AckTier preferences were saved, but the running device name could not be synchronized")

func boolPtr(v bool) *bool { return &v }

func (svc *SingboxService) AckTierOverview() acktier.Overview {
	return svc.ackTier.Overview()
}

func (svc *SingboxService) AckTierPing(ctx context.Context, target string) (*client.PingResult, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	return svc.ackTier.Ping(ctx, target)
}

func (svc *SingboxService) AckTierNetCheck(ctx context.Context) (*client.NetCheckReport, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	return svc.ackTier.NetCheck(ctx)
}

func (svc *SingboxService) AckTierLookupDNS(name string) (acktier.DNSResult, error) {
	return svc.ackTier.LookupDNS(name)
}

func (svc *SingboxService) AckTierRefreshNetwork() error {
	return svc.ackTier.RefreshNetwork()
}

func (svc *SingboxService) AckTierPreferences() (acktier.Preferences, error) {
	preferences, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return preferences, err
	}
	preferences.ServerURL = svc.ackTierDefaultServerURL(preferences.ServerURL)
	preferences.EnableUPnP = boolPtr(preferences.UPnPEnabled())
	preferences.EnableLANDiscovery = boolPtr(preferences.LANDiscoveryEnabled())
	preferences.RelayMode = preferences.EffectiveRelayMode()
	if _, err := os.Stat(svc.paths.AckTierOwnerTrustPath()); err == nil {
		preferences.OwnerTrustConfigured = true
	}
	return preferences, nil
}

func (svc *SingboxService) ackTierDefaultServerURL(saved string) string {
	if saved != "" {
		return saved
	}
	if svc.ackTier != nil {
		if active := svc.ackTier.ActiveServerURL(); active != "" {
			return active
		}
	}
	return pairedAckTierCenter(svc.paths)
}

func (svc *SingboxService) readStoredAckTierPreferences() (acktier.Preferences, error) {
	var preferences acktier.Preferences
	data, err := os.ReadFile(svc.paths.AckTierPreferencesPath())
	if errors.Is(err, os.ErrNotExist) {
		return preferences, nil
	}
	if err != nil {
		return preferences, err
	}
	err = json.Unmarshal(data, &preferences)
	return preferences, err
}

func (svc *SingboxService) SaveAckTierPreferences(ctx context.Context, preferences acktier.Preferences, updateUDP, updateHostname bool) (acktier.Preferences, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	current, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return current, err
	}
	preferences.TransportListeners = current.TransportListeners
	if !updateUDP {
		preferences.UDPListen = current.UDPListen
	}
	if !updateHostname {
		preferences.Hostname = current.Hostname
	}
	if err := svc.writeAckTierPreferences(preferences); err != nil {
		return current, err
	}
	if updateHostname && svc.ackTier != nil {
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		changed, err := svc.ackTier.UpdateHostname(ctx, preferences.Hostname)
		if err != nil {
			logging.Error("core.acktier", "%s", ErrAckTierHostnameSync)
			return preferences, ErrAckTierHostnameSync
		}
		if changed {
			logging.Info("core.acktier", "AckTier device name updated without restarting")
		}
	}
	return svc.AckTierPreferences()
}

func (svc *SingboxService) SaveAckTierTransportListeners(listeners client.TransportListeners) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	preferences, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return err
	}
	preferences.TransportListeners = &listeners
	if err := svc.writeAckTierPreferences(preferences); err != nil {
		return err
	}
	logging.Info("core.acktier", "AckTier transport listeners saved for next start")
	return nil
}

func (svc *SingboxService) SaveAckTierOwnerTrust(content string) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.AckTierStatus().Status == "unsupported" {
		return acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return ErrAckTierShuttingDown
	}
	raw := []byte(strings.TrimSpace(content))
	if err := acktier.ValidateOwnerTrustJSON(raw); err != nil {
		return err
	}
	if err := writePrivateStateFile(svc.paths.AckTierOwnerTrustPath(), append(raw, '\n')); err != nil {
		logging.Error("core.acktier", "Could not write AckTier owner trust file")
		return err
	}
	logging.Info("core.acktier", "AckTier owner trust saved")
	return nil
}

func (svc *SingboxService) SetAckTierPeerTransport(peer string, proto types.TransportProto) error {
	if svc.ackTier == nil {
		return acktier.ErrUnsupported
	}
	return svc.ackTier.SetPeerTransport(peer, proto)
}

func (svc *SingboxService) SetAckTierPeerRelay(peer, relay string, hops []types.PeerRelayHopSpec) error {
	if svc.ackTier == nil {
		return acktier.ErrUnsupported
	}
	if err := svc.ackTier.SetPeerRelay(peer, relay, hops); err != nil {
		return err
	}
	logging.Info("core.acktier", "AckTier relay path updated")
	return nil
}

func (svc *SingboxService) DeleteAckTierEnrollment() error {
	return svc.deleteAckTierEnrollment(nil)
}

func (svc *SingboxService) deleteAckTierEnrollment(resetSigner func(string) error) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.AckTierStatus().Status == "unsupported" {
		return acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return ErrAckTierShuttingDown
	}
	if svc.ackTier.Status().P2P != nil {
		return acktier.ErrP2PConflict
	}
	preferences, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return err
	}
	if err := svc.clearAckTierResume(); err != nil {
		return err
	}
	if err := svc.stopAckTier(); err != nil {
		return err
	}
	changed := preferences.ServerURL != "" || preferences.Hostname != ""
	if resetSigner != nil {
		if err := resetSigner(preferences.TLSCAFile); err != nil {
			return err
		}
		changed = changed || preferences.TLSCAFile != "" || preferences.AllowInsecureHTTP
		preferences.TLSCAFile = ""
		preferences.AllowInsecureHTTP = false
	}
	if changed {
		preferences.ServerURL = ""
		preferences.Hostname = ""
		if err := svc.writeAckTierPreferences(preferences); err != nil {
			return err
		}
	}
	for _, stateFile := range []string{svc.paths.AckTierStatePath(), svc.paths.AckTierOwnerTrustPath()} {
		if err := os.Remove(stateFile); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	logging.Info("core.acktier", "AckTier local enrollment deleted")
	return nil
}

func (svc *SingboxService) writeAckTierPreferences(preferences acktier.Preferences) error {
	data, err := json.Marshal(preferences)
	if err == nil {
		err = writePrivateStateFile(svc.paths.AckTierPreferencesPath(), data)
	}
	if err != nil {
		logging.Error("core.acktier", "Could not save AckTier preferences")
		return err
	}
	logging.Info("core.acktier", "AckTier preferences saved")
	return nil
}

func (svc *SingboxService) AckTierLogs(limit int) string {
	var lines []string
	for _, entry := range logging.ListToolLogs(0) {
		if entry.Tag == "core.acktier" {
			lines = append(lines, fmt.Sprintf("%s [%s] %s",
				time.UnixMilli(entry.Time).Format(time.RFC3339), strings.ToUpper(entry.Level), entry.Message))
		}
	}
	return strings.Join(lines[max(0, len(lines)-limit):], "\n")
}
