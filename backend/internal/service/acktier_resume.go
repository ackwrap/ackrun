package service

import (
	"context"
	"errors"
	"os"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
)

const ackTierP2PResume = "p2p"

// Save the active network separately from editable preferences. Manual stop
// clears the intent; closing the backend leaves it intact.
func (svc *SingboxService) saveAckTierResume() error {
	server := svc.ackTier.ActiveServerURL()
	if svc.ackTier.Status().P2P != nil {
		server = ackTierP2PResume
	}
	if server == "" {
		return nil
	}
	if err := writePrivateStateFile(svc.paths.AckTierResumePath(), []byte(server+"\n")); err != nil {
		logging.Error("core.acktier", "Could not save mesh startup state: %v", err)
		return errors.New("AckTier is running, but its startup state could not be saved")
	}
	return nil
}

func (svc *SingboxService) clearAckTierResume() error {
	if err := os.Remove(svc.paths.AckTierResumePath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		logging.Error("core.acktier", "Could not clear mesh startup state: %v", err)
		return errors.New("Could not clear AckTier startup state")
	}
	return nil
}

// ResumeAckTier runs independently of sing-box. A short retry window
// tolerates WAN and DNS coming up later than the management service.
func (svc *SingboxService) ResumeAckTier(ctx context.Context) {
	if mobileOS() && svc.mobileSession == nil {
		// The management-only host has no OS permission to open a tunnel.
		return
	}
	const attempts = 5
	for attempt := 1; attempt <= attempts; attempt++ {
		resumed, err := svc.resumeAckTierOnce(ctx)
		if err == nil {
			if resumed {
				logging.Info("core.acktier", "Restored mesh networking after Ackwrap startup")
			}
			return
		}
		if ctx.Err() != nil || svc.closing.Load() {
			return
		}
		if attempt == attempts || errors.Is(err, acktier.ErrAwaitingAuthorization) || errors.Is(err, ErrInvalidAckTierConfig) {
			logging.Error("core.acktier", "Could not restore mesh networking after Ackwrap startup: %v", err)
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(5 * time.Second):
		}
	}
}

func (svc *SingboxService) resumeAckTierOnce(ctx context.Context) (bool, error) {
	svc.ackTierMu.Lock()
	defer svc.ackTierMu.Unlock()
	status := svc.AckTierStatus()
	if ctx.Err() != nil || svc.closing.Load() || status.Status == "unsupported" || status.Mode != "" {
		return false, nil
	}
	raw, err := os.ReadFile(svc.paths.AckTierResumePath())
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if strings.TrimSpace(string(raw)) == ackTierP2PResume {
		_, err := svc.startAckTierP2PLocked(ctx, acktier.P2PStart{}, "", false, false)
		return err == nil, err
	}
	if _, err := os.Stat(svc.paths.AckTierStatePath()); err != nil {
		return false, err
	}
	preferences, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return false, err
	}
	cfg := acktier.Config{ServerURL: strings.TrimSpace(string(raw))}
	if _, err := svc.prepareAckTierConfig(&cfg, preferences); err != nil {
		return false, err
	}
	// Resume an existing profile without invoking trusted-node self-enrollment.
	_, err = svc.ackTier.Start(ctx, cfg)
	return err == nil, err
}
