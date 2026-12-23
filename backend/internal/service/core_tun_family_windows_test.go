package service

import "testing"

func TestWindowsTUNIPv6Policy(t *testing.T) {
	for mask, want := range map[uint64]bool{0: true, 0x20: true, 0x01: true, 0x10: true, 0x11: false, 0xff: false} {
		if got := windowsTUNIPv6Enabled(mask); got != want {
			t.Fatalf("DisabledComponents=%#x: got %t, want %t", mask, got, want)
		}
	}
}
