//go:build linux && cgo && with_musl

package service

import "testing"

func TestEmbeddedOpenWrtVPNProfiles(t *testing.T) {
	for name, config := range map[string]string{
		"openvpn-client": `{
			"endpoints":[{"type":"openvpn-client","tag":"vpn","server":"127.0.0.1","server_port":1194,
				"tls":{"peer_fingerprint":["dd9dd03d942400ad4c1400879bda98f4fa097183aa9a91a1423cdd42a3e183d7"]}}],
			"dns":{"servers":[{"type":"openvpn","tag":"vpn-dns","endpoint":"vpn"}]},
			"route":{"final":"vpn"}
		}`,
		"openconnect": `{
			"endpoints":[{"type":"openconnect","tag":"vpn","server":"https://127.0.0.1:443"}],
			"dns":{"servers":[{"type":"openconnect","tag":"vpn-dns","endpoint":"vpn"}]},
			"route":{"final":"vpn"}
		}`,
		"tailscale": `{
			"endpoints":[{"type":"tailscale","tag":"vpn","control_url":"http://127.0.0.1:8080","ssh_server":false}],
			"dns":{"servers":[{"type":"tailscale","tag":"vpn-dns","endpoint":"vpn"}]},
			"route":{"final":"vpn"}
		}`,
	} {
		t.Run(name, func(t *testing.T) {
			// Validate production registries without opening listeners, logging
			// into a control plane, or starting a VPN device.
			if err := checkEmbeddedConfig(NewEmbeddedCore(), []byte(config)); err != nil {
				t.Fatal(err)
			}
		})
	}
}
