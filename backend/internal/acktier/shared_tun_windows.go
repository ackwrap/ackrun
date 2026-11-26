package acktier

import (
	"io"

	tun "github.com/sagernet/sing-tun"
)

var _ tun.WinTun = (*sharedTUN)(nil)

func (s *sharedTUN) ReadPacket() ([]byte, func(), error) {
	device := s.Tun.(tun.WinTun)
	for {
		packet, release, err := device.ReadPacket()
		if err != nil {
			return nil, nil, err
		}
		if !s.routeToMesh(packet) {
			return packet, release, nil
		}
		release()
	}
}

func (s *sharedTUN) Read(buffer []byte) (int, error) {
	packet, release, err := s.ReadPacket()
	if err != nil {
		return 0, err
	}
	defer release()
	if len(packet) > len(buffer) {
		return 0, io.ErrShortBuffer
	}
	return copy(buffer, packet), nil
}

func (s *sharedTUN) meshOutput() io.Writer { return s.Tun }
