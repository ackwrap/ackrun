//go:build linux && !android

package acktier

import (
	"errors"
	"fmt"

	"github.com/sagernet/nftables"
	"github.com/sagernet/nftables/binaryutil"
	"github.com/sagernet/nftables/expr"
	tun "github.com/sagernet/sing-tun"
)

func installMeshBypass(ifindex int) (func() error, error) {
	conn, err := nftables.New(nftables.AsLasting())
	if err != nil {
		return nil, fmt.Errorf("open AckTier bypass rules: %w", err)
	}
	// NFT_TABLE_F_OWNER ties the lifetime of the table to this connection,
	// including an unclean process exit. Never take over an existing table.
	const tableOwner = 0x2
	table := conn.CreateTable(&nftables.Table{
		Name: "ackwrap_acktier", Family: nftables.TableFamilyINet, Flags: tableOwner,
	})
	const bypassMark = tun.DefaultAutoRedirectOutputMark
	const redirectMarkBits = tun.DefaultAutoRedirectInputMark | bypassMark | tun.DefaultAutoRedirectResetMark
	addBypass := func(chain *nftables.Chain, interfaceMatch expr.Any) {
		conn.AddRule(&nftables.Rule{
			Table: table, Chain: chain,
			Exprs: []expr.Any{
				interfaceMatch,
				&expr.Cmp{Register: 1, Op: expr.CmpOpEq, Data: binaryutil.NativeEndian.PutUint32(uint32(ifindex))},
				&expr.Meta{Register: 1, Key: expr.MetaKeyMARK},
				&expr.Bitwise{SourceRegister: 1, DestRegister: 1, Len: 4,
					Mask: binaryutil.NativeEndian.PutUint32(^uint32(redirectMarkBits)),
					Xor:  binaryutil.NativeEndian.PutUint32(bypassMark)},
				&expr.Meta{Register: 1, Key: expr.MetaKeyMARK, SourceRegister: true},
			},
		})
	}
	output := conn.AddChain(&nftables.Chain{
		Name: "output", Table: table, Hooknum: nftables.ChainHookOutput,
		// Run before sing-tun can intercept local output. A filter chain
		// leaves the existing kernel route in place after marking the packet.
		Priority: nftables.ChainPriorityRef(*nftables.ChainPriorityMangle - 1),
		Type:     nftables.ChainTypeFilter,
	})
	addBypass(output, &expr.Meta{Register: 1, Key: expr.MetaKeyOIF})

	prerouting := conn.AddChain(&nftables.Chain{
		Name: "prerouting", Table: table, Hooknum: nftables.ChainHookPrerouting,
		// Read the selected mesh route after firewall mangle, before sing-tun.
		Priority: nftables.ChainPriorityRef(*nftables.ChainPriorityMangle + 1),
		Type:     nftables.ChainTypeFilter,
	})
	addBypass(prerouting, &expr.Fib{Register: 1, FlagDADDR: true, FlagMARK: true, ResultOIF: true})
	if err := conn.Flush(); err != nil {
		return nil, errors.Join(fmt.Errorf("install AckTier bypass rules: %w", err), conn.CloseLasting())
	}
	return conn.CloseLasting, nil
}
