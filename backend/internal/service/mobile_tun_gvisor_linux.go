//go:build linux && with_gvisor

package service

import (
	"github.com/sagernet/gvisor/pkg/tcpip/link/fdbased"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

var _ tun.GVisorTun = (*packetFlowTUN)(nil)

// Android's mixed stack must send all packet fragments in one datagram.
func (device *packetFlowTUN) WritePacket(pkt *stack.PacketBuffer) (int, error) {
	raw, err := device.SyscallConn()
	if err != nil {
		return 0, err
	}
	var n int
	var writeErr error
	err = raw.Control(func(fd uintptr) {
		n, writeErr = unix.Writev(int(fd), pkt.AsSlices())
	})
	if err != nil {
		return 0, err
	}
	return n, writeErr
}

func (device *packetFlowTUN) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	ep, err := fdbased.New(&fdbased.Options{
		FDs:                  []int{int(device.Fd())},
		MTU:                  device.mtu,
		ProcessorsPerChannel: 1,
		RXChecksumOffload:    true,
	})
	return ep, stack.NICOptions{}, err
}
