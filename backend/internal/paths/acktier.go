package paths

import "path/filepath"

func (p *Paths) AckTierP2PStatePath() string {
	return filepath.Join(p.DataDir, ".acktier-p2p-state.json")
}

func (p *Paths) AckTierOwnerTrustPath() string {
	return filepath.Join(p.DataDir, ".acktier-owner-trust.json")
}

func (p *Paths) AckTierTrustedNodeDir() string {
	return filepath.Join(p.DataDir, ".acktier-trusted-node")
}

func (p *Paths) AckTierResumePath() string {
	return filepath.Join(p.DataDir, ".acktier-resume")
}
