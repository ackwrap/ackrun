package paths

import "path/filepath"

func (p *Paths) AckTierOwnerTrustPath() string {
	return filepath.Join(p.DataDir, ".acktier-owner-trust.json")
}

func (p *Paths) AckTierTrustedNodeDir() string {
	return filepath.Join(p.DataDir, ".acktier-trusted-node")
}
