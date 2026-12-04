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

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
)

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

func (svc *SingboxService) SaveAckTierPreferences(preferences acktier.Preferences, updateUDP bool) (acktier.Preferences, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	current, err := svc.AckTierPreferences()
	if err != nil {
		return current, err
	}
	preferences.TransportListeners = current.TransportListeners
	if !updateUDP {
		preferences.UDPListen = current.UDPListen
	}
	return preferences, svc.writeAckTierPreferences(preferences)
}

func (svc *SingboxService) SaveAckTierTransportListeners(listeners client.TransportListeners) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	preferences, err := svc.AckTierPreferences()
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

func (svc *SingboxService) DeleteAckTierEnrollment() error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.AckTierStatus().Status == "unsupported" {
		return acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return ErrAckTierShuttingDown
	}
	preferences, err := svc.AckTierPreferences()
	if err != nil {
		return err
	}
	if err := svc.stopAckTier(); err != nil {
		return err
	}
	if preferences.ServerURL != "" || preferences.Hostname != "" {
		preferences.ServerURL = ""
		preferences.Hostname = ""
		if err := svc.writeAckTierPreferences(preferences); err != nil {
			return err
		}
	}
	if err := os.Remove(svc.paths.AckTierStatePath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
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
