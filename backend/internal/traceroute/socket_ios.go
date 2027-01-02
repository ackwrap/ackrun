package traceroute

import (
	"net"

	"golang.org/x/net/icmp"
)

func (p *icmpProber) openSocket(_ func(int) error) error {
	// x/net uses Darwin's unprivileged ICMP datagram socket for udp4/udp6.
	// The wire protocol is still ICMP, including the embedded echo in a TTL error.
	network, address := "udp6", "::"
	if p.ipv4 {
		network, address = "udp4", "0.0.0.0"
	}
	conn, err := icmp.ListenPacket(network, address)
	if err != nil {
		return err
	}
	p.conn = conn
	p.peer = &net.UDPAddr{IP: p.dstIP}
	if p.ipv4 {
		p.setTTL = conn.IPv4PacketConn().SetTTL
	} else {
		p.setTTL = conn.IPv6PacketConn().SetHopLimit
	}
	return nil
}
