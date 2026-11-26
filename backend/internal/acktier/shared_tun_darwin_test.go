package acktier

import (
	"bytes"
	"encoding/binary"
	"net/netip"
	"testing"

	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

type framedMemoryTUN struct {
	tun.Tun
	reads  *bytes.Reader
	writes bytes.Buffer
}

func (t *framedMemoryTUN) Read(p []byte) (int, error)  { return t.reads.Read(p) }
func (t *framedMemoryTUN) Write(p []byte) (int, error) { return t.writes.Write(p) }

func TestSharedUTUNCarriesNativeAndMeshPackets(t *testing.T) {
	local := netip.MustParsePrefix("fd7a:115c:a1e0::2/48")
	peer := netip.MustParseAddr("fd7a:115c:a1e0::3")
	overlay := make([]byte, 40)
	overlay[0] = 0x60
	copy(overlay[8:24], local.Addr().AsSlice())
	copy(overlay[24:40], peer.AsSlice())
	wireOverlay := binary.BigEndian.AppendUint32(nil, unix.AF_INET6)
	wireOverlay = append(wireOverlay, overlay...)
	wireProxy := binary.BigEndian.AppendUint32(nil, unix.AF_INET)
	wireProxy = append(wireProxy, append([]byte{0x45}, make([]byte, 19)...)...)
	raw := &framedMemoryTUN{reads: bytes.NewReader(append(wireOverlay, wireProxy...))}
	shared := &sharedTUN{Tun: raw}
	mesh := newMeshDevice("utun1", meshMTU)
	mesh.addresses.Store(&meshAddresses{ipv6: local})
	shared.mesh.Store(mesh)

	// A utun read delivers one datagram, including its address-family header.
	first := make([]byte, len(wireOverlay))
	if n, err := shared.Read(first); err != nil || !bytes.Equal(first[:n], wireProxy) {
		t.Fatalf("proxy read %x, %v", first[:n], err)
	}
	select {
	case packet := <-mesh.incoming:
		if !bytes.Equal(packet, overlay) {
			t.Fatalf("mesh read %x, want bare IPv6 %x", packet, overlay)
		}
	default:
		t.Fatal("overlay packet was not delivered to AckTier")
	}
	if n, err := shared.meshOutput().Write(overlay); err != nil || n != len(overlay) || !bytes.Equal(raw.writes.Bytes(), wireOverlay) {
		t.Fatalf("utun write %x, n=%d, err=%v", raw.writes.Bytes(), n, err)
	}
}
