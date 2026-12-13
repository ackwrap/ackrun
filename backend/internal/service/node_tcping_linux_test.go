//go:build linux && !android

package service

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestResolveTCPingServerRejectsLoopbackOnlyDNS(t *testing.T) {
	resolverFile := filepath.Join(t.TempDir(), "resolv.conf")
	if err := os.WriteFile(resolverFile, []byte("nameserver 127.0.0.1\nnameserver ::1\n"), 0600); err != nil {
		t.Fatal(err)
	}
	originalFiles := controlPlaneResolverFiles
	controlPlaneResolverFiles = []string{resolverFile}
	t.Cleanup(func() { controlPlaneResolverFiles = originalFiles })

	_, err := resolveTCPingServer(context.Background(), "example.com")
	if err == nil || !strings.Contains(err.Error(), "non-loopback system DNS") {
		t.Fatalf("resolve error = %v", err)
	}
}
