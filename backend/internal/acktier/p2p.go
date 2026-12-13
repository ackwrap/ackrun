package acktier

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"time"

	"github.com/ackwrap/acktier/pkg/client"
)

var (
	ErrP2PConflict       = errors.New("Stop the current mesh before switching networks")
	ErrP2PAdmin          = errors.New("An active AckTier P2P administrator is required")
	ErrP2PPending        = errors.New("Only approved members can be revoked")
	ErrP2PStart          = errors.New("Could not start the AckTier P2P network")
	ErrP2PPolicyConflict = client.ErrDecentralizedPolicyConflict
)

// A nil request on a P2P start means resume the existing identity. Never
// route these requests through Up: that registers a node with a center.
type P2PStart struct {
	StatePath string
	Init      *client.DecentralizedInitRequest
	Join      *client.DecentralizedJoinRequest
	Recovery  *client.DecentralizedRecoveryImportRequest
}

func (p P2PStart) Resume() bool {
	return p.Init == nil && p.Join == nil && p.Recovery == nil
}

func (p P2PStart) start(ctx context.Context, node *client.Node, hostname string) error {
	var err error
	switch {
	case p.Init != nil:
		req := *p.Init
		req.Hostname = hostname
		_, err = node.InitDecentralized(ctx, req)
	case p.Join != nil:
		req := *p.Join
		req.Hostname = hostname
		_, err = node.JoinDecentralized(ctx, req)
	case p.Recovery != nil:
		req := *p.Recovery
		req.Hostname = hostname
		_, err = node.ImportDecentralizedRecovery(ctx, req)
	default:
		err = node.ResumeDecentralizedIfConfigured(ctx)
	}
	// Errors from the SDK may quote an invite, relay address or recovery data.
	if err != nil || !node.DecentralizedStatus().Enabled {
		return ErrP2PStart
	}
	return nil
}

type P2PStatus struct {
	Enabled         bool          `json:"enabled"`
	IsAdmin         bool          `json:"isAdmin"`
	NetworkID       string        `json:"networkId"`
	PolicyVersion   uint64        `json:"policyVersion"`
	PendingApproval bool          `json:"pendingApproval"`
	PendingJoins    []pendingJoin `json:"pendingJoins,omitempty"`
	Relays          []string      `json:"relays,omitempty"`
}

type P2PPolicySnapshot struct {
	NetworkID   string          `json:"networkId"`
	Version     uint64          `json:"version"`
	VersionText string          `json:"versionText"`
	ExpiresAt   time.Time       `json:"expiresAt"`
	Policy      json.RawMessage `json:"policy"`
}

type pendingJoin struct {
	NodeKey     string    `json:"nodeKey"`
	Hostname    string    `json:"hostname"`
	RequestedAt time.Time `json:"requestedAt"`
}

// The SDK includes single-use join codes in PendingJoins. Only return the
// public fields used by the embedded card, including before authorization.
func publicP2PStatus(d *client.DecentralizedStatus) *P2PStatus {
	if d == nil || !d.Enabled {
		return nil
	}
	s := &P2PStatus{
		Enabled: true, IsAdmin: d.IsAdmin, NetworkID: d.NetworkID,
		PolicyVersion: d.PolicyVersion, PendingApproval: d.PendingApproval,
	}
	for _, item := range d.PendingJoins {
		s.PendingJoins = append(s.PendingJoins, pendingJoin{item.NodeKey.String(), item.Hostname, item.ReceivedAt})
	}
	for _, raw := range d.Relays {
		if u, err := url.Parse(raw); err == nil && u.Host != "" && (u.Scheme == "ws" || u.Scheme == "wss") {
			s.Relays = append(s.Relays, u.Scheme+"://"+u.Host)
		}
	}
	return s
}
