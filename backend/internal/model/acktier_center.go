package model

import (
	"net/netip"
	"time"

	"github.com/ackwrap/acktier/pkg/types"
)

type AckTierCenterNode struct {
	ID         types.NodeID   `json:"id,string"`
	Name       string         `json:"name"`
	Hostname   string         `json:"hostname"`
	OS         string         `json:"os"`
	IPv4       netip.Addr     `json:"ipv4,omitzero"`
	IPv6       netip.Addr     `json:"ipv6,omitzero"`
	Routes     []netip.Prefix `json:"routes,omitempty"`
	Online     bool           `json:"online"`
	KeyRevoked bool           `json:"key_revoked,omitempty"`
	LastSeen   time.Time      `json:"last_seen,omitzero"`
}

type AckTierCenterJoinRequest struct {
	NodeKey  types.PublicKey `json:"node_key"`
	Hostname string          `json:"hostname"`
	OS       string          `json:"os,omitempty"`
	Routes   []netip.Prefix  `json:"routes,omitempty"`
	LastSeen time.Time       `json:"last_seen,omitzero"`
}

type AckTierCenterKey struct {
	ID        string    `json:"id"`
	Label     string    `json:"label"`
	Reusable  bool      `json:"reusable"`
	Revoked   bool      `json:"revoked"`
	UsedCount int       `json:"used_count"`
	ExpiresAt time.Time `json:"expires_at,omitzero"`
}

type AckTierCenterNewKey struct {
	AckTierCenterKey
	Key string `json:"key"`
}

type AckTierCenterPublication struct {
	Version   string    `json:"version,omitempty"`
	ExpiresAt time.Time `json:"expires_at,omitzero"`
}
