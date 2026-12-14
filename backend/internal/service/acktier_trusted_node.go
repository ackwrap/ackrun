package service

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/ackwrap/ackrun/internal/acktier"
	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/trustednode"
	"github.com/ackwrap/acktier/pkg/types"
)

var (
	ErrAckTierTrustedNotPaired = errors.New("Pair this device as a trusted node first")
	ErrAckTierTrustedPaired    = errors.New("This trusted node is already paired")
	ErrAckTierTrustedInput     = errors.New("Invalid trusted node settings")
	errAckTierTrustedLocalJoin = errors.New("Could not enroll this router with the paired AckTier center. Check the center connection and active signed policy, then retry")
)

// AckTierTrustedNodeService owns the policy signer independently of the mesh
// session. Only an explicit enrollment reset removes it from use.
type AckTierTrustedNodeService struct {
	dir         string
	mesh        *SingboxService
	ctx         context.Context
	cancel      context.CancelFunc
	mu          sync.RWMutex
	stopRenewal context.CancelFunc
	renewalDone chan struct{}
}

func NewAckTierTrustedNodeService(mesh *SingboxService) *AckTierTrustedNodeService {
	if mesh == nil || mesh.paths == nil {
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &AckTierTrustedNodeService{
		dir: mesh.paths.AckTierTrustedNodeDir(), mesh: mesh,
		ctx: ctx, cancel: cancel,
	}
}

func (svc *AckTierTrustedNodeService) Status() (trustednode.Status, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	return svc.status()
}

func (svc *AckTierTrustedNodeService) status() (trustednode.Status, error) {
	status, err := trustednode.Inspect(svc.dir)
	status.Paired = status.Paired && status.CenterURL != ""
	return status, err
}

func pairedAckTierCenter(p *paths.Paths) string {
	status, err := trustednode.Inspect(p.AckTierTrustedNodeDir())
	if err == nil && status.Paired {
		return status.CenterURL
	}
	return ""
}

func (svc *SingboxService) enrollLocalTrustedAckTier(ctx context.Context, cfg acktier.Config) error {
	dir := svc.paths.AckTierTrustedNodeDir()
	joinCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	cc, err := trustednode.NewClient(dir, cfg.ServerURL, cfg.TLSCAFile)
	if err == nil {
		defer cc.CloseIdleConnections()
		err = trustednode.JoinLocal(joinCtx, cc, dir, svc.paths.AckTierStatePath(), cfg.ServerURL, cfg.TLSCAFile, true)
	}
	if err != nil {
		logging.Error("acktier.trusted_node", "%s", errAckTierTrustedLocalJoin)
		return errAckTierTrustedLocalJoin
	}
	logging.Info("acktier.trusted_node", "Verified this router's enrollment with the paired AckTier center")
	return nil
}

func (svc *AckTierTrustedNodeService) Start() {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if err := os.RemoveAll(svc.detachedSignerDir()); err != nil {
		logging.Error("acktier.trusted_node", "Could not finish removing the former local signer state")
	}
	status, err := svc.status()
	if err != nil {
		logging.Error("acktier.trusted_node", "Could not read the local signer state")
		return
	}
	if status.Paired {
		preferences, err := svc.mesh.readStoredAckTierPreferences()
		if err != nil {
			logging.Error("acktier.trusted_node", "Could not read TLS settings for policy renewal")
			return
		}
		svc.startRenewal(preferences.TLSCAFile)
	}
}

func (svc *AckTierTrustedNodeService) startRenewal(tlsCA string) {
	if svc.renewalDone != nil || svc.ctx.Err() != nil {
		return
	}
	ctx, cancel := context.WithCancel(svc.ctx)
	done := make(chan struct{})
	svc.stopRenewal = cancel
	svc.renewalDone = done
	go func() {
		defer close(done)
		trustednode.WatchRenewal(ctx, svc.dir, "", tlsCA)
	}()
}

func (svc *AckTierTrustedNodeService) stopSignerRenewal() {
	if svc.renewalDone == nil {
		return
	}
	svc.stopRenewal()
	<-svc.renewalDone
	svc.stopRenewal = nil
	svc.renewalDone = nil
}

func (svc *AckTierTrustedNodeService) Close() {
	svc.cancel()
	svc.mu.Lock()
	defer svc.mu.Unlock()
	svc.stopSignerRenewal()
}

func (svc *AckTierTrustedNodeService) ResetLocalEnrollment() error {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.ctx.Err() != nil {
		return ErrAckTierShuttingDown
	}
	return svc.mesh.deleteAckTierEnrollment(svc.removeSigner)
}

func (svc *AckTierTrustedNodeService) detachedSignerDir() string {
	return svc.dir + ".deleting"
}

func (svc *AckTierTrustedNodeService) removeSigner(tlsCA string) error {
	detached := svc.detachedSignerDir()
	if err := os.RemoveAll(detached); err != nil {
		return err
	}
	info, err := os.Lstat(svc.dir)
	if errors.Is(err, os.ErrNotExist) {
		svc.stopSignerRenewal()
		return nil
	}
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return errors.New("trusted signer path is not a directory")
	}
	wasRenewing := svc.renewalDone != nil
	svc.stopSignerRenewal()
	// Detach first so an interrupted cleanup cannot reactivate the old signer.
	if err := os.Rename(svc.dir, detached); err != nil {
		if wasRenewing {
			svc.startRenewal(tlsCA)
		}
		return err
	}
	if err := os.RemoveAll(detached); err != nil {
		return err
	}
	logging.Info("acktier.trusted_node", "Removed the local trusted signer and stopped policy renewal")
	return nil
}

func (svc *AckTierTrustedNodeService) Pair(ctx context.Context, server, code string) error {
	server = strings.TrimRight(strings.TrimSpace(server), "/")
	code = strings.TrimSpace(code)
	config := acktier.Config{ServerURL: server}
	if err := config.Validate(); err != nil {
		return fmt.Errorf("%w: %v", ErrAckTierTrustedInput, err)
	}
	u, _ := url.Parse(config.ServerURL) // Config.Validate already parsed this URL.
	if u.Path != "" || len(code) != 32 || strings.ContainsAny(code, " \t\r\n") {
		return fmt.Errorf("%w: enter a center origin and its 32-character pairing code", ErrAckTierTrustedInput)
	}

	svc.mu.Lock()
	defer svc.mu.Unlock()
	if err := svc.ctx.Err(); err != nil {
		return err
	}
	status, err := svc.status()
	if err != nil {
		return err
	}
	if status.Paired {
		return ErrAckTierTrustedPaired
	}
	preferences, err := svc.mesh.readStoredAckTierPreferences()
	if err != nil {
		return err
	}
	if _, err := trustednode.PairAndConnect(ctx, svc.dir, config.ServerURL, code, preferences.TLSCAFile); err != nil {
		logging.Error("acktier.trusted_node", "Trusted node pairing did not complete")
		return err
	}
	svc.startRenewal(preferences.TLSCAFile)
	logging.Info("acktier.trusted_node", "Trusted node paired; automatic policy renewal started")
	return nil
}

// controller always uses the paired center. The caller cannot select a target
// for authenticated signer operations.
func (svc *AckTierTrustedNodeService) controller() (*client.ControllerClient, error) {
	if err := svc.ctx.Err(); err != nil {
		return nil, err
	}
	status, err := svc.status()
	if err != nil {
		return nil, err
	}
	if !status.Paired {
		return nil, ErrAckTierTrustedNotPaired
	}
	preferences, err := svc.mesh.readStoredAckTierPreferences()
	if err != nil {
		return nil, err
	}
	return trustednode.NewClient(svc.dir, status.CenterURL, preferences.TLSCAFile)
}

func (svc *AckTierTrustedNodeService) Publish(ctx context.Context, policy []byte, ttl time.Duration, version uint64) error {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	defer cc.CloseIdleConnections()
	_, err = trustednode.Publish(ctx, cc, svc.dir, "", policy, ttl, false, version)
	if err == nil {
		logging.Info("acktier.trusted_node", "Published a signed AckTier policy")
	}
	return err
}

func (svc *AckTierTrustedNodeService) PrepareMember(ctx context.Context, nodeKey, name string, policy []byte) (trustednode.Member, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return trustednode.Member{}, err
	}
	defer cc.CloseIdleConnections()
	return trustednode.PrepareMember(ctx, cc, svc.dir, nodeKey, name, policy)
}

func (svc *AckTierTrustedNodeService) Renew(ctx context.Context, ttl time.Duration) error {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	defer cc.CloseIdleConnections()
	_, err = trustednode.Renew(ctx, cc, svc.dir, ttl)
	if err == nil {
		logging.Info("acktier.trusted_node", "Renewed the signed AckTier policy")
	}
	return err
}

func (svc *AckTierTrustedNodeService) Requests(ctx context.Context) ([]types.OwnerJoinRequest, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return nil, err
	}
	defer cc.CloseIdleConnections()
	items, err := cc.OwnerJoinRequests(ctx)
	for i := range items {
		items[i].Endpoints = nil
	}
	return items, err
}

func (svc *AckTierTrustedNodeService) Nodes(ctx context.Context) ([]types.PeerNode, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return nil, err
	}
	defer cc.CloseIdleConnections()
	items, err := cc.Nodes(ctx)
	for i := range items {
		items[i].Endpoints = nil
	}
	return items, err
}

func (svc *AckTierTrustedNodeService) Keys(ctx context.Context) ([]types.PreAuthKey, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return nil, err
	}
	defer cc.CloseIdleConnections()
	items, err := cc.ListPreAuthKeys(ctx)
	for i := range items {
		items[i].Key = ""
	}
	return items, err
}

func (svc *AckTierTrustedNodeService) RejectRequest(ctx context.Context, key types.PublicKey) error {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	defer cc.CloseIdleConnections()
	if err := cc.RejectOwnerJoinRequest(ctx, key.String()); err != nil {
		logging.Error("acktier.trusted_node", "Could not reject an AckTier join request")
		return err
	}
	logging.Info("acktier.trusted_node", "Rejected an AckTier join request")
	return nil
}

func (svc *AckTierTrustedNodeService) CreateKey(ctx context.Context, label string, reusable bool, ttlHours int) (types.PreAuthKey, error) {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return types.PreAuthKey{}, err
	}
	defer cc.CloseIdleConnections()
	key, err := cc.CreateKey(ctx, label, reusable, ttlHours)
	if err == nil {
		logging.Info("acktier.trusted_node", "Created an AckTier enrollment key")
	}
	return key, err
}

func (svc *AckTierTrustedNodeService) RevokeKey(ctx context.Context, id string) error {
	svc.mu.RLock()
	defer svc.mu.RUnlock()
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	defer cc.CloseIdleConnections()
	err = cc.RevokeKey(ctx, id)
	if err == nil {
		logging.Info("acktier.trusted_node", "Revoked an AckTier enrollment key")
	}
	return err
}
