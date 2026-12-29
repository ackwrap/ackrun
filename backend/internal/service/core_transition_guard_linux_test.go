//go:build linux

package service

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestTUNIPv6GuardFailsClosedBeforeReplacingCore(t *testing.T) {
	for _, scenario := range []string{"foreign", "unowned", "inet", "ip6", "ip", "invalid", "missing"} {
		t.Run(scenario, func(t *testing.T) {
			g := &nftTUNIPv6Guard{path: filepath.Join(t.TempDir(), "guard")}
			g.run = func(input string, args ...string) ([]byte, error) {
				switch strings.Join(args, " ") {
				case "-j list tables":
					if scenario == "missing" {
						return nil, os.ErrNotExist
					}
					if scenario == "foreign" || scenario == "unowned" {
						owner := tunIPv6Owner
						if scenario == "foreign" {
							owner = "other"
						}
						return []byte(`{"nftables":[{"table":{"family":"inet","name":"ackwrap_tun_ipv6","comment":"` + owner + `"}}]}`), nil
					}
				case "-j list flowtables":
					if scenario == "inet" || scenario == "ip6" || scenario == "ip" {
						return []byte(`{"nftables":[{"flowtable":{"family":"` + scenario + `","name":"test","table":"test"}}]}`), nil
					}
				case "-c -f -":
					if scenario == "invalid" {
						return nil, errors.New("rule rejected")
					}
				case "-s -j list table inet ackwrap_tun_ipv6":
					return []byte(`{"nftables":[{"table":{"comment":"` + tunIPv6Owner + `"}}]}`), nil
				default:
					t.Fatalf("preflight attempted a write: %v", args)
				}
				return []byte(`{"nftables":[]}`), nil
			}
			core := newEmbeddedServiceFixture(t, `{}`, embeddedCoreFixture{})
			core.ipv6Guard = g
			live := &embeddedRun{}
			core.embeddedRun = live
			err := core.checkCoreStartPermissions(&coreLaunchConfig{network: activeTUNState{Enabled: true}, blockIPv6: true})
			if (err == nil) != (scenario == "ip") || core.embeddedRun != live || core.lastError != "" {
				t.Fatalf("incorrect preflight or live core disturbed: %v", err)
			}
			core.embeddedRun = nil
			if _, err := os.Stat(g.path); !os.IsNotExist(err) {
				t.Fatal("preflight claimed ownership")
			}
			if _, err := g.fingerprint(); err == nil {
				t.Fatal("empty nft table accepted as protection")
			}
		})
	}
}

func TestNFTTransitionGuardOwnershipOffloadAndAtomicRules(t *testing.T) {
	for _, scenario := range []string{"new", "existing", "foreign", "offload", "apply-failure", "remove-failure"} {
		t.Run(scenario, func(t *testing.T) {
			var calls []string
			var script string
			present := scenario == "existing" || scenario == "foreign" || scenario == "remove-failure"
			g := &nftTransitionGuard{statePath: filepath.Join(t.TempDir(), "guard")}
			if present {
				if err := os.WriteFile(g.statePath, []byte(legacyTransitionGuardOwner+"\n[]\n"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			g.run = func(input string, args ...string) ([]byte, error) {
				call := strings.Join(args, " ")
				calls = append(calls, call)
				if call == "-j list flowtables" {
					if scenario == "offload" {
						return []byte(`{"nftables":[{"flowtable":{"family":"inet","table":"fw4","name":"ft"}}]}`), nil
					}
					return []byte(`{"nftables":[]}`), nil
				}
				if call == "-j list tables" {
					owner := transitionGuardOwner
					if scenario == "foreign" {
						owner = "someone else"
					}
					if present {
						return []byte(`{"nftables":[{"table":{"family":"inet","name":"ackwrap_transition","comment":"` + owner + `"}}]}`), nil
					}
					return []byte(`{"nftables":[]}`), nil
				}
				if call == "-f -" {
					script = input
					if scenario == "apply-failure" {
						return nil, errors.New("apply failed")
					}
					present = true
					return nil, nil
				}
				if call == "delete table inet ackwrap_transition" {
					if scenario == "remove-failure" {
						return nil, errors.New("delete failed")
					}
					present = false
					return nil, nil
				}
				t.Fatalf("unexpected command: %s", call)
				return nil, nil
			}
			err := g.Enable(nil, []string{"acktier"})
			fails := scenario == "foreign" || scenario == "offload" || scenario == "apply-failure"
			if (err != nil) != fails {
				t.Fatalf("Enable error=%v", err)
			}
			if scenario == "foreign" || scenario == "offload" {
				if strings.Contains(strings.Join(calls, " "), "-f") {
					t.Fatal("modified foreign/offloaded firewall")
				}
				return
			}
			for _, want := range []string{
				"hook prerouting priority -199; policy accept", "meta l4proto != tcp return",
				"tcp flags & (syn | ack) != syn return", `iifname "acktier" return`, "fib daddr type local return",
				"hook forward priority -1; policy drop", "hook output priority 300; policy drop",
				`oifname "lo" accept`, "meta mark 0x2024 accept", "ct direction reply accept",
			} {
				if !strings.Contains(script, want) {
					t.Fatalf("missing %q", want)
				}
			}
			if strings.Contains(script, "ct state established") || strings.Contains(script, "flush ruleset") || strings.Contains(script, "delete table inet fw4") {
				t.Fatal("unsafe firewall exemption or cleanup")
			}
			if _, err := os.Stat(g.statePath); err != nil {
				t.Fatal("missing durable guard intent")
			}
			if scenario == "apply-failure" {
				return
			}
			// Simulate a fresh backend: protection must be removable after readiness.
			restarted := &nftTransitionGuard{run: g.run, statePath: g.statePath}
			releaseStart := len(calls)
			err = restarted.Disable()
			if len(calls) <= releaseStart || calls[releaseStart] != "-j list tables" {
				t.Fatalf("release did not use the table inventory: %v", calls[releaseStart:])
			}
			if scenario == "remove-failure" {
				if err == nil || !present {
					t.Fatal("removal failure did not retain guard")
				}
				if _, err := os.Stat(g.statePath); err != nil {
					t.Fatal("lost recovery marker")
				}
			} else if err != nil || present {
				t.Fatalf("Disable error=%v present=%t", err, present)
			}
		})
	}
}

func TestNFTTransitionGuardMixedModeDoesNotInspectFirewall(t *testing.T) {
	g := &nftTransitionGuard{statePath: filepath.Join(t.TempDir(), "absent"), run: func(string, ...string) ([]byte, error) {
		t.Fatal("mixed-only startup queried firewall")
		return nil, nil
	}}
	if err := g.Disable(); err != nil {
		t.Fatal(err)
	}
}
