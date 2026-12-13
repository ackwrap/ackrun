package service

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
)

// NewNode writes device keys before it validates an invitation. File existence
// alone therefore does not imply that there is a network to resume.
func (svc *SingboxService) savedAckTierP2P() (bool, string, error) {
	f, err := os.Open(svc.paths.AckTierP2PStatePath())
	if errors.Is(err, os.ErrNotExist) {
		return false, "", nil
	}
	if err != nil {
		return false, "", acktier.ErrP2PStart
	}
	defer f.Close()
	var profile struct {
		Hostname      string `json:"hostname"`
		Decentralized struct {
			Enabled bool `json:"enabled"`
		} `json:"decentralized"`
	}
	if json.NewDecoder(f).Decode(&profile) != nil {
		return false, "", acktier.ErrP2PStart
	}
	return profile.Decentralized.Enabled, profile.Hostname, nil
}

func (svc *SingboxService) StartAckTierP2P(ctx context.Context, req acktier.P2PStart, hostname string, replace bool) (acktier.Status, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.ackTier == nil || svc.ackTier.Status().Status == "unsupported" {
		return acktier.Status{}, acktier.ErrUnsupported
	}
	if svc.closing.Load() {
		return acktier.Status{}, ErrAckTierShuttingDown
	}
	return svc.startAckTierP2PLocked(ctx, req, hostname, replace, false)
}

func (svc *SingboxService) startAckTierP2PLocked(ctx context.Context, req acktier.P2PStart, hostname string, replace, restart bool) (acktier.Status, error) {
	current := svc.ackTier.Status()
	// Explicit replacement from the running card may restart P2P, but must
	// never interrupt center enrollment or an unrelated active session.
	replacingActive := current.P2P != nil && replace && !req.Resume()
	if current.Mode != "" && (current.P2P == nil || !restart && !replacingActive) {
		return current, acktier.ErrP2PConflict
	}
	saved, name, err := svc.savedAckTierP2P()
	if err != nil {
		return current, err
	}
	if req.Resume() {
		if !saved {
			return current, acktier.ErrP2PStart
		}
		hostname = name
	} else if saved && !replace {
		return current, acktier.ErrP2PConflict
	}
	prefs, err := svc.readStoredAckTierPreferences()
	if err != nil {
		return current, ErrInvalidAckTierConfig
	}
	if hostname == "" {
		hostname = prefs.Hostname
	}
	listeners := prefs.Listeners()
	if listeners.Validate() != nil {
		return current, ErrInvalidAckTierConfig
	}
	if err := ctx.Err(); err != nil {
		return current, err
	}
	if restart || replacingActive {
		if err := svc.stopAckTier(); err != nil {
			return svc.AckTierStatus(), err
		}
	}
	req.StatePath = svc.paths.AckTierP2PStatePath()
	status, err := svc.ackTier.Start(ctx, acktier.Config{
		Hostname: hostname, P2P: &req, TransportListeners: &listeners,
		EnableUPnP: prefs.EnableUPnP, EnableLANDiscovery: prefs.EnableLANDiscovery,
	})
	if err == nil {
		err = svc.saveAckTierResume()
	}
	return status, err
}

func (svc *SingboxService) DeleteAckTierP2P() error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.closing.Load() {
		return ErrAckTierShuttingDown
	}
	if svc.ackTier == nil || svc.ackTier.Status().Status == "unsupported" {
		return acktier.ErrUnsupported
	}
	if svc.ackTier.Status().Mode != "" {
		return acktier.ErrP2PConflict
	}
	if raw, err := os.ReadFile(svc.paths.AckTierResumePath()); err == nil && string(raw) == ackTierP2PResume+"\n" {
		if err := svc.clearAckTierResume(); err != nil {
			return err
		}
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.Remove(svc.paths.AckTierP2PStatePath()); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	logging.Info("core.acktier", "Deleted local AckTier P2P identity")
	return nil
}

func (svc *SingboxService) ackTierAdminAction(action string, run func(*client.Node) error) error {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.closing.Load() {
		return ErrAckTierShuttingDown
	}
	if svc.ackTier == nil {
		return acktier.ErrUnsupported
	}
	node, err := svc.ackTier.P2PAdmin()
	if err == nil {
		err = run(node)
	}
	if err != nil {
		logging.Error("core.acktier", "AckTier P2P %s failed", action)
	} else {
		logging.Info("core.acktier", "AckTier P2P %s completed", action)
	}
	return err
}

func (svc *SingboxService) InviteAckTierP2P(ttl time.Duration, auto bool) (*client.DecentralizedInviteResponse, error) {
	var invite *client.DecentralizedInviteResponse
	err := svc.ackTierAdminAction("invite", func(node *client.Node) error {
		var err error
		invite, err = node.CreateDecentralizedInvite(ttl, auto)
		return err
	})
	return invite, err
}

func (svc *SingboxService) UpdateAckTierP2PMember(key types.PublicKey, approve bool) (*acktier.P2PStatus, error) {
	action := "revoke"
	if approve {
		action = "approve"
	}
	var result *acktier.P2PStatus
	err := svc.ackTierAdminAction(action, func(node *client.Node) error {
		if approve {
			if err := node.ApproveDecentralizedJoin(key); err != nil {
				return err
			}
		} else {
			if key.String() == node.Status().SelfNodePublicKey {
				return ErrInvalidAckTierConfig
			}
			for _, pending := range node.DecentralizedStatus().PendingJoins {
				if pending.NodeKey == key {
					return acktier.ErrP2PPending
				}
			}
			if err := node.RevokeDecentralizedMember(key); err != nil {
				return err
			}
		}
		result = svc.ackTier.Status().P2P
		return nil
	})
	return result, err
}

func (svc *SingboxService) ExportAckTierP2P(passphrase string) (json.RawMessage, error) {
	var recovery []byte
	err := svc.ackTierAdminAction("recovery export", func(node *client.Node) error {
		var err error
		recovery, err = node.ExportDecentralizedRecovery(passphrase)
		return err
	})
	return recovery, err
}

func (svc *SingboxService) AckTierP2PPolicy() (*acktier.P2PPolicySnapshot, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.closing.Load() {
		return nil, ErrAckTierShuttingDown
	}
	if svc.ackTier == nil {
		return nil, acktier.ErrUnsupported
	}
	return svc.ackTier.P2PPolicy()
}

func (svc *SingboxService) PublishAckTierP2PPolicy(rawPolicy []byte, expectedNetworkID string, expectedVersion uint64) (*acktier.P2PStatus, error) {
	svc.lifecycleMu.Lock()
	defer svc.lifecycleMu.Unlock()
	if svc.closing.Load() {
		return nil, ErrAckTierShuttingDown
	}
	if svc.ackTier == nil {
		return nil, acktier.ErrUnsupported
	}
	status, err := svc.ackTier.PublishP2PPolicy(rawPolicy, expectedNetworkID, expectedVersion)
	if err != nil {
		logging.Error("acktier.p2p", "AckTier P2P policy publish failed")
		if errors.Is(err, acktier.ErrP2PAdmin) || errors.Is(err, client.ErrDecentralizedPolicyConflict) || errors.Is(err, acktier.ErrUnsupported) {
			return nil, err
		}
		var pathErr *os.PathError
		if errors.As(err, &pathErr) {
			return nil, err
		}
		return nil, ErrInvalidAckTierConfig
	}
	logging.Info("acktier.p2p", "Published signed AckTier P2P policy")
	return status, nil
}
