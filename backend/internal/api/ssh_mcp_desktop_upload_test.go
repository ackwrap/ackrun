package api

import (
	"bytes"
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/service"
)

func connectSSHUploadTestClient(t *testing.T, ctx context.Context, router http.Handler, token string) *mcp.ClientSession {
	t.Helper()
	server := httptest.NewServer(router)
	t.Cleanup(server.Close)
	client := mcp.NewClient(&mcp.Implementation{Name: "upload-fixture", Version: "1"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint: server.URL + service.SSHMCPEndpoint, HTTPClient: &http.Client{Transport: mcpTokenTransport{token}},
		MaxRetries: -1,
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = session.Close() })
	return session
}

func TestSSHMCPDesktopUploadDiscovery(t *testing.T) {
	router, settings, _, token := newMCPTestRouter(t)
	enabled := true
	if _, err := settings.UpdateSettings(model.SSHMCPSettingsRequest{Enabled: true, LocalEnabled: &enabled}); err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name, peer, host string
		desktop          bool
	}{
		{name: "loopback", peer: "127.0.0.1:50000", desktop: service.SSHMCPDesktopUploadSupported},
		{name: "IPv6 loopback", peer: "[::1]:50000", host: "[::1]:8080", desktop: service.SSHMCPDesktopUploadSupported},
		{name: "LAN peer with loopback Host", peer: "192.168.1.42:50000"},
		{name: "loopback peer with LAN Host", peer: "127.0.0.1:50000", host: "192.168.1.1:8080"},
	} {
		t.Run(test.name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			t.Cleanup(cancel)
			session := connectSSHUploadTestClient(t, ctx, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				r.RemoteAddr = test.peer
				if test.host != "" {
					r.Host = test.host
				}
				router.ServeHTTP(w, r)
			}), token)
			listed, err := session.ListTools(ctx, nil)
			if err != nil {
				t.Fatal(err)
			}
			var desktop, ticket bool
			for _, tool := range listed.Tools {
				desktop = desktop || tool.Name == "ssh_upload_local"
				ticket = ticket || tool.Name == "upload_file"
			}
			if desktop != test.desktop || !ticket {
				t.Fatalf("desktop upload exposed = %v, want %v; ticket = %v", desktop, test.desktop, ticket)
			}
			if !desktop {
				result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "ssh_upload_local", Arguments: map[string]any{
					"host_id": service.SSHMCPLocalHostID, "path": "unavailable.bin", "source_path": "unavailable.bin",
				}})
				if err == nil && !result.IsError {
					t.Fatal("client could call an unavailable desktop upload tool")
				}
			}
		})
	}
}

func TestSSHMCPDesktopUploadLocalDrive(t *testing.T) {
	if !service.SSHMCPDesktopUploadSupported {
		t.Skip("desktop drive upload is only available on Windows")
	}
	router, settings, _, token := newMCPTestRouter(t)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	t.Cleanup(cancel)
	session := connectSSHUploadTestClient(t, ctx, router, token)
	directory := t.TempDir()
	source, dest := filepath.Join(directory, "source file.bin"), filepath.Join(directory, "target.bin")
	content := bytes.Repeat([]byte("local-binary\x00"), 100<<10)
	if err := os.WriteFile(source, content, 0o600); err != nil {
		t.Fatal(err)
	}
	digest := sha1.Sum(content)
	checksum := hex.EncodeToString(digest[:])
	call := func(sourcePath, sha string, overwrite bool) (*model.SSHMCPTransferResult, string) {
		t.Helper()
		result, err := session.CallTool(ctx, &mcp.CallToolParams{Name: "ssh_upload_local", Arguments: map[string]any{
			"host_id": service.SSHMCPLocalHostID, "path": dest, "source_path": sourcePath, "sha1": sha, "overwrite": overwrite,
		}})
		if err != nil {
			t.Fatal(err)
		}
		var reply struct {
			Data  *model.SSHMCPTransferResult `json:"data"`
			Error string                      `json:"error"`
		}
		if err := json.Unmarshal([]byte(result.Content[0].(*mcp.TextContent).Text), &reply); err != nil {
			t.Fatal(err)
		}
		return reply.Data, reply.Error
	}
	if _, failure := call(source, checksum, false); !strings.HasPrefix(failure, "SSH_MCP_LOCAL_DISABLED:") {
		t.Fatal("desktop upload did not require local MCP access")
	}
	enabled := true
	if _, err := settings.UpdateSettings(model.SSHMCPSettingsRequest{Enabled: true, LocalEnabled: &enabled}); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []string{"relative.bin", `\\127.0.0.1\fixture\source.bin`, `\\.\NUL`, source + ":stream", directory} {
		if _, failure := call(invalid, checksum, false); failure == "" {
			t.Fatal("desktop upload accepted a non-local or non-regular source")
		}
	}
	if _, err := os.Stat(dest); !os.IsNotExist(err) {
		t.Fatal("a rejected upload created the destination")
	}
	result, failure := call(source, checksum, false)
	if failure != "" || result == nil || !result.Success || result.Bytes != int64(len(content)) || result.SHA1 != checksum {
		t.Fatal("desktop source upload did not return the verified binary transfer receipt")
	}
	if err := os.WriteFile(source, []byte("different"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, failure := call(source, checksum, true); !strings.HasPrefix(failure, "SSH_MCP_CHECKSUM_MISMATCH:") {
		t.Fatal("desktop source checksum mismatch was not rejected")
	}
	actual, err := os.ReadFile(dest)
	if err != nil || !bytes.Equal(content, actual) {
		t.Fatal("checksum mismatch replaced the original destination")
	}
}
