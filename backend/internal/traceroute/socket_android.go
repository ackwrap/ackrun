package traceroute

import (
	"encoding/binary"
	"net"
	"os"
	"syscall"
	"time"

	"golang.org/x/net/ipv4"
	"golang.org/x/net/ipv6"
	"golang.org/x/sys/unix"
)

// A ping socket uses ICMP without requiring CAP_NET_RAW. Linux delivers
// TTL errors on the socket's error queue, separately from echo replies.
func (p *icmpProber) openSocket(protect func(int) error) error {
	family, level, recvErr := unix.AF_INET6, unix.IPPROTO_IPV6, unix.IPV6_RECVERR
	var local unix.Sockaddr = &unix.SockaddrInet6{}
	if p.ipv4 {
		family, level, recvErr = unix.AF_INET, unix.IPPROTO_IP, unix.IP_RECVERR
		local = &unix.SockaddrInet4{}
	}
	fd, err := unix.Socket(family, unix.SOCK_DGRAM|unix.SOCK_CLOEXEC, p.protocol)
	if err != nil {
		return err
	}
	file := os.NewFile(uintptr(fd), "icmp")
	defer file.Close()
	if protect != nil {
		if err := protect(fd); err != nil {
			return err
		}
	}
	if err := unix.SetsockoptInt(fd, level, recvErr, 1); err != nil {
		return err
	}
	if err := unix.Bind(fd, local); err != nil {
		return err
	}
	conn, err := net.FilePacketConn(file)
	if err != nil {
		return err
	}
	udp, ok := conn.(*net.UDPConn)
	if !ok {
		conn.Close()
		return unix.EPROTOTYPE
	}
	raw, err := udp.SyscallConn()
	if err != nil {
		conn.Close()
		return err
	}
	p.conn = udp
	p.peer = &net.UDPAddr{IP: p.dstIP}
	// The kernel replaces the echo ID with the port assigned at bind.
	p.echoID = udp.LocalAddr().(*net.UDPAddr).Port
	if p.ipv4 {
		p.setTTL = ipv4.NewPacketConn(udp).SetTTL
	} else {
		p.setTTL = ipv6.NewPacketConn(udp).SetHopLimit
	}
	p.readReply = func(buf []byte) (receivedProbe, bool, error) {
		return p.readAndroidReply(raw, buf)
	}
	return nil
}

func (p *icmpProber) readAndroidReply(raw syscall.RawConn, buf []byte) (receivedProbe, bool, error) {
	var control [256]byte
	var from unix.Sockaddr
	var recvErr error
	var n, oob int
	// RawConn.Read integrates both queues with SetReadDeadline and cancellation.
	err := raw.Read(func(fd uintptr) bool {
		for {
			n, oob, _, from, recvErr = unix.Recvmsg(int(fd), buf, control[:], unix.MSG_ERRQUEUE|unix.MSG_DONTWAIT)
			if recvErr == unix.EAGAIN {
				oob = 0
				n, from, recvErr = unix.Recvfrom(int(fd), buf, unix.MSG_DONTWAIT)
				// An error may have arrived between the two reads.
				if recvErr == unix.EHOSTUNREACH || recvErr == unix.ENETUNREACH || recvErr == unix.ECONNREFUSED {
					continue
				}
			}
			if recvErr != unix.EINTR {
				return recvErr != unix.EAGAIN
			}
		}
	})
	if err != nil {
		return receivedProbe{}, false, err
	}
	if recvErr != nil {
		return receivedProbe{}, false, recvErr
	}
	var ip net.IP
	switch addr := from.(type) {
	case *unix.SockaddrInet4:
		ip = addr.Addr[:]
	case *unix.SockaddrInet6:
		ip = addr.Addr[:]
	}
	if oob == 0 {
		return p.decodeReply(buf[:n], ip)
	}
	if !ip.Equal(p.dstIP) || n < 8 || (p.ipv4 && buf[0] != byte(ipv4.ICMPTypeEcho)) || (!p.ipv4 && buf[0] != byte(ipv6.ICMPTypeEchoRequest)) {
		return receivedProbe{}, false, nil
	}
	seq, ok := echoHeaderSequence(buf[:n], p.echoID)
	if !ok {
		return receivedProbe{}, false, nil
	}
	msgs, err := unix.ParseSocketControlMessage(control[:oob])
	if err != nil {
		return receivedProbe{}, false, err
	}
	for _, msg := range msgs {
		if p.ipv4 && msg.Header.Level == unix.IPPROTO_IP && msg.Header.Type == unix.IP_RECVERR ||
			!p.ipv4 && msg.Header.Level == unix.IPPROTO_IPV6 && msg.Header.Type == unix.IPV6_RECVERR {
			if hop := pingErrorSource(msg.Data, p.ipv4); hop != nil {
				return receivedProbe{seq: seq, finish: time.Now(), ip: hop}, true, nil
			}
		}
	}
	return receivedProbe{}, false, nil
}

// Linux places SO_EE_OFFENDER (the replying router) after sock_extended_err.
// The destination returned by recvmsg itself is the original target.
func pingErrorSource(data []byte, v4 bool) net.IP {
	const errSize = 16
	if len(data) < errSize+2 {
		return nil
	}
	family := binary.NativeEndian.Uint16(data[errSize:])
	origin, kind := data[4], data[5]
	if v4 && origin == unix.SO_EE_ORIGIN_ICMP && family == unix.AF_INET && len(data) >= errSize+unix.SizeofSockaddrInet4 &&
		(kind == byte(ipv4.ICMPTypeTimeExceeded) || kind == byte(ipv4.ICMPTypeDestinationUnreachable)) {
		return net.IP(data[errSize+4 : errSize+8])
	}
	if !v4 && origin == unix.SO_EE_ORIGIN_ICMP6 && family == unix.AF_INET6 && len(data) >= errSize+unix.SizeofSockaddrInet6 &&
		(kind == byte(ipv6.ICMPTypeTimeExceeded) || kind == byte(ipv6.ICMPTypeDestinationUnreachable)) {
		return net.IP(data[errSize+8 : errSize+24])
	}
	return nil
}
