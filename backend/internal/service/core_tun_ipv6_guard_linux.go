//go:build linux && !android

package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/paths"
)

const (
	tunIPv6Table = "ackwrap_tun_ipv6"
	tunIPv6Owner = "Ackwrap IPv4 TUN guard v1"
)

// No exception for marks, previously established outbound flows, or excluded
// interfaces. Retain loopback, link control and responses to inbound management.
// nft create table accepts a block but can silently omit its chains. Keep
// exclusive creation and chain installation separate in one atomic batch.
const tunIPv6Rules = `create table inet ` + tunIPv6Table + ` { comment "` + tunIPv6Owner + `"; }
table inet ` + tunIPv6Table + ` {
    chain output {
        type filter hook output priority 300; policy accept;
        oifname "lo" accept
        meta nfproto ipv6 ct direction reply accept
        meta nfproto ipv6 icmpv6 type { nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept
        meta nfproto ipv6 counter drop
    }
    chain forward {
        type filter hook forward priority -1; policy accept;
        meta nfproto ipv6 counter drop
    }
}
`

type nftTUNIPv6Guard struct {
	path string
	run  func(string, ...string) ([]byte, error)
}

func newTUNIPv6Guard(p *paths.Paths) tunIPv6Guard {
	return &nftTUNIPv6Guard{path: p.TUNIPv6GuardPath(), run: runCoreNFT}
}

func (g *nftTUNIPv6Guard) checkFlows() error {
	data, err := readNFTFlowtables(g.run)
	if err != nil {
		return err
	}
	return checkFlowtableFamilies(data, false, true, "IPv6 forwarding")
}

func (g *nftTUNIPv6Guard) rules() (string, error) {
	present, err := ownedCoreTable(g.run, tunIPv6Table, tunIPv6Owner)
	if err != nil {
		return "", err
	}
	if err := g.checkFlows(); err != nil {
		return "", err
	}
	if !present {
		return tunIPv6Rules, nil
	}
	if _, err := os.Stat(g.path); err != nil {
		return "", errors.New("IPv6 guard table has no local ownership record")
	}
	return "delete table inet " + tunIPv6Table + "\n" + tunIPv6Rules, nil
}

func (g *nftTUNIPv6Guard) preflight() error {
	rules, err := g.rules()
	if err != nil {
		return err
	}
	if _, err = g.run(rules, "-c", "-f", "-"); err != nil {
		return fmt.Errorf("cannot enforce IPv6 isolation on an IPv4 TUN: %w", err)
	}
	return nil
}

func (g *nftTUNIPv6Guard) fingerprint() (string, error) {
	// Ignore counters, which change as soon as the table receives traffic.
	data, err := g.run("", "-s", "-j", "list", "table", "inet", tunIPv6Table)
	var rules struct {
		NFTables []struct {
			Table struct{ Comment string }
			Chain struct{ Name, Hook string }
			Rule  struct {
				Chain string
				Expr  []struct {
					Match struct {
						Left  struct{ Meta struct{ Key string } }
						Right json.RawMessage
					}
					Drop json.RawMessage
				}
			}
		}
	}
	if err != nil || json.Unmarshal(data, &rules) != nil {
		return "", errors.New("cannot verify IPv6 TUN protection")
	}
	hooks, drops := map[string]bool{}, map[string]bool{}
	owned := false
	for _, obj := range rules.NFTables {
		owned = owned || obj.Table.Comment == tunIPv6Owner
		if obj.Chain.Hook == obj.Chain.Name {
			hooks[obj.Chain.Name] = true
		}
		if e := obj.Rule.Expr; len(e) == 3 && e[0].Match.Left.Meta.Key == "nfproto" && string(e[0].Match.Right) == `"ipv6"` && e[2].Drop != nil {
			drops[obj.Rule.Chain] = true
		}
	}
	if !owned || !hooks["output"] || !hooks["forward"] || !drops["output"] || !drops["forward"] {
		return "", errors.New("incomplete IPv6 TUN protection")
	}
	return coreConfigDigest(data), nil
}

func (g *nftTUNIPv6Guard) enable() error {
	rules, err := g.rules()
	if err != nil {
		return err
	}
	if err = writePrivateStateFile(g.path, []byte("pending")); err != nil {
		return err
	}
	if _, err = g.run(rules, "-f", "-"); err != nil {
		return fmt.Errorf("failed to install IPv6 TUN protection: %w", err)
	}
	digest, err := g.fingerprint()
	if err != nil {
		return err
	}
	if err = writePrivateStateFile(g.path, []byte(digest)); err != nil {
		return err
	}
	logging.Info("core.tun", "IPv4-only TUN: blocking local and forwarded IPv6 egress")
	return nil
}

func (g *nftTUNIPv6Guard) verify() error {
	saved, err := os.ReadFile(g.path)
	if err != nil {
		return err
	}
	current, err := g.fingerprint()
	if err != nil {
		return err
	}
	if string(saved) != current {
		return errors.New("IPv6 TUN protection changed")
	}
	return g.checkFlows()
}

func (g *nftTUNIPv6Guard) disable() error {
	if _, err := os.Stat(g.path); os.IsNotExist(err) {
		return nil
	} else if err != nil {
		return err
	}
	present, err := ownedCoreTable(g.run, tunIPv6Table, tunIPv6Owner)
	if err != nil {
		return err
	}
	if present {
		if _, err = g.run("", "delete", "table", "inet", tunIPv6Table); err != nil {
			return fmt.Errorf("failed to remove IPv6 TUN protection: %w", err)
		}
	}
	return os.Remove(g.path)
}
