package acktier

import (
	"io"

	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/buf"
)

var _ tun.DarwinTUN = (*sharedTUN)(nil)

func (s *sharedTUN) Read(buffer []byte) (int, error) {
	for {
		n, err := s.Tun.Read(buffer)
		if err != nil || n <= tun.PacketOffset || !s.routeToMesh(buffer[tun.PacketOffset:n]) {
			return n, err
		}
	}
}

func (s *sharedTUN) BatchRead() ([]*buf.Buffer, error) {
	device := s.Tun.(tun.DarwinTUN)
	for {
		batch, err := device.BatchRead()
		if err != nil || len(batch) == 0 || s.mesh.Load() == nil {
			return batch, err
		}
		forProxy := batch[:0]
		for _, packet := range batch {
			if s.routeToMesh(packet.Bytes()) {
				packet.Release()
			} else {
				forProxy = append(forProxy, packet)
			}
		}
		clear(batch[len(forProxy):])
		if len(forProxy) > 0 {
			return forProxy, nil
		}
	}
}

func (s *sharedTUN) BatchWrite(buffers []*buf.Buffer) error {
	return s.Tun.(tun.DarwinTUN).BatchWrite(buffers)
}

func (s *sharedTUN) meshOutput() io.Writer { return utunWriter{s.Tun} }

type utunWriter struct{ io.Writer }

func (w utunWriter) Write(packet []byte) (int, error) {
	if len(packet) == 0 {
		return 0, nil
	}
	framed := make([]byte, tun.PacketOffset+len(packet))
	tun.PacketFillHeader(framed, tun.PacketIPVersion(packet))
	copy(framed[tun.PacketOffset:], packet)
	n, err := w.Writer.Write(framed)
	return max(0, n-tun.PacketOffset), err
}
