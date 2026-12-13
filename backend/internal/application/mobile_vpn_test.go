package application

import (
	"strings"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestConnectVPNDoesNotReplaceInvalidManagedProfileWithDirect(t *testing.T) {
	f := newEmbeddedBridgeFixture(t)
	node := f.node(1080)
	if err := f.app.store.SetConfigGenerateRequest(&model.ConfigGenerateRequest{TUNIPv4Address: "invalid"}); err != nil {
		t.Fatal(err)
	}
	for _, enabled := range []bool{true, false} {
		if err := f.app.store.SetNodeEnabled(node.UID, enabled); err != nil {
			t.Fatal(err)
		}
		err := f.app.ConnectVPN()
		if err == nil || !strings.Contains(err.Error(), "prepare VPN configuration") || f.paths.HasActiveConfigFile() || f.app.singbox.IsRunning() {
			t.Fatalf("initial configuration error was lost (enabled=%v): %v", enabled, err)
		}
	}
}
