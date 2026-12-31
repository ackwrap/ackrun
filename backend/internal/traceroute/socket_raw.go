//go:build !android && !ios

package traceroute

import (
	"net"

	"golang.org/x/net/ipv4"
	"golang.org/x/net/ipv6"
)

func (p *icmpProber) openSocket(_ func(int) error) error {
	network, address := "ip6:ipv6-icmp", "::"
	if p.ipv4 {
		network, address = "ip4:icmp", "0.0.0.0"
	}
	conn, err := listenICMPPacket(network, address)
	if err != nil {
		return err
	}
	p.conn = conn
	p.peer = &net.IPAddr{IP: p.dstIP}
	if p.ipv4 {
		p.setTTL = ipv4.NewPacketConn(conn).SetTTL
	} else {
		p.setTTL = ipv6.NewPacketConn(conn).SetHopLimit
	}
	return nil
}
