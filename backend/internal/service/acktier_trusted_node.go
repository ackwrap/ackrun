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

// AckTierTrustedNodeService owns the policy signer independently of the local
// mesh session. Clearing or stopping that session must not affect this signer.
type AckTierTrustedNodeService struct {
	dir    string
	mesh   *SingboxService
	ctx    context.Context
	cancel context.CancelFunc
	mu     sync.Mutex
	done   chan struct{}
}

func NewAckTierTrustedNodeService(mesh *SingboxService) *AckTierTrustedNodeService {
	// The signer configuration is exposed by the OpenWrt WebUI.
	if _, err := os.Stat("/etc/openwrt_release"); err != nil {
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &AckTierTrustedNodeService{
		dir: mesh.paths.AckTierTrustedNodeDir(), mesh: mesh,
		ctx: ctx, cancel: cancel,
	}
}

func (svc *AckTierTrustedNodeService) Status() (trustednode.Status, error) {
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
	status, err := svc.Status()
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
	if svc.done != nil || svc.ctx.Err() != nil {
		return
	}
	done := make(chan struct{})
	svc.done = done
	go func() {
		defer close(done)
		trustednode.WatchRenewal(svc.ctx, svc.dir, "", tlsCA)
	}()
}

func (svc *AckTierTrustedNodeService) Close() {
	svc.cancel()
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.done != nil {
		<-svc.done
	}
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
	status, err := svc.Status()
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
	status, err := svc.Status()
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
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	_, err = trustednode.Publish(ctx, cc, svc.dir, "", policy, ttl, false, version)
	if err == nil {
		logging.Info("acktier.trusted_node", "Published a signed AckTier policy")
	}
	return err
}

func (svc *AckTierTrustedNodeService) PrepareMember(ctx context.Context, nodeKey, name string, policy []byte) (trustednode.Member, error) {
	cc, err := svc.controller()
	if err != nil {
		return trustednode.Member{}, err
	}
	return trustednode.PrepareMember(ctx, cc, svc.dir, nodeKey, name, policy)
}

func (svc *AckTierTrustedNodeService) Renew(ctx context.Context, ttl time.Duration) error {
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	_, err = trustednode.Renew(ctx, cc, svc.dir, ttl)
	if err == nil {
		logging.Info("acktier.trusted_node", "Renewed the signed AckTier policy")
	}
	return err
}

func (svc *AckTierTrustedNodeService) Requests(ctx context.Context) ([]types.OwnerJoinRequest, error) {
	cc, err := svc.controller()
	if err != nil {
		return nil, err
	}
	items, err := cc.OwnerJoinRequests(ctx)
	for i := range items {
		items[i].Endpoints = nil
	}
	return items, err
}

func (svc *AckTierTrustedNodeService) Keys(ctx context.Context) ([]types.PreAuthKey, error) {
	cc, err := svc.controller()
	if err != nil {
		return nil, err
	}
	items, err := cc.ListPreAuthKeys(ctx)
	for i := range items {
		items[i].Key = ""
	}
	return items, err
}

func (svc *AckTierTrustedNodeService) CreateKey(ctx context.Context, label string, reusable bool, ttlHours int) (types.PreAuthKey, error) {
	cc, err := svc.controller()
	if err != nil {
		return types.PreAuthKey{}, err
	}
	key, err := cc.CreateKey(ctx, label, reusable, ttlHours)
	if err == nil {
		logging.Info("acktier.trusted_node", "Created an AckTier enrollment key")
	}
	return key, err
}

func (svc *AckTierTrustedNodeService) RevokeKey(ctx context.Context, id string) error {
	cc, err := svc.controller()
	if err != nil {
		return err
	}
	err = cc.RevokeKey(ctx, id)
	if err == nil {
		logging.Info("acktier.trusted_node", "Revoked an AckTier enrollment key")
	}
	return err
}
