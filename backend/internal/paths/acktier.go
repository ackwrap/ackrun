package paths

import "path/filepath"

func (p *Paths) AckTierOwnerTrustPath() string {
	return filepath.Join(p.DataDir, ".acktier-owner-trust.json")
}
