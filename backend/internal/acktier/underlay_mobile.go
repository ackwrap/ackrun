//go:build android || ios

package acktier

import (
	"errors"
	"net"

	"github.com/ackwrap/acktier/pkg/client"
	"github.com/ackwrap/acktier/pkg/types"
)

func openStandalonePacketDevice(func() client.StatusResponse) (client.PacketDevice, error) {
	return nil, errors.New("Mobile system VPN session is required to start AckTier")
}

func prepareUnderlay(baseDialer net.Dialer) (net.Dialer, func() error, error) {
	return baseDialer, func() error { return nil }, nil
}

func configureStandaloneCard(_ string, self types.PeerNode) error {
	if !self.IPv4.IsValid() && !self.IPv6.IsValid() {
		return errors.New("AckTier Control Service does not allocate effective group address")
	}
	return nil
}

func standaloneDeviceError(err error) error {
	return err
}
