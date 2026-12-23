//go:build linux && !android

package service

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestAppUpdateRetriesFakeIPWithConfiguredResolvers(t *testing.T) {
	fake := localTestDNS(t, "198.18.0.70", "fc00::7")
	real := localTestDNS(t, "127.0.0.1", "fc00::8")
	custom := localTestDNS(t, "192.0.2.19", "2001:db8::14")
	pools, err := normalizeDeviceFakeIPCIDRs("192.0.2.0/24", "2001:db8::/32")
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != "release.test:"+fmt.Sprint(r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr).Port) {
			t.Error("lost original update hostname")
		}
		fmt.Fprint(w, `{"tag_name":"v1.6.4","assets":[{"name":"ackwrap_1.6.4_linux_amd64.deb"}]}`)
	}))
	defer server.Close()
	endpoint := "http://release.test:" + fmt.Sprint(server.Listener.Addr().(*net.TCPAddr).Port)
	for _, test := range []struct {
		name, initial string
		fallback      []string
		wantFakeIP    bool
	}{
		{"real answer needs no fallback", real, nil, false},
		{"first DNS returns FakeIP", fake, []string{fake, real}, false},
		{"second DNS returns FakeIP", fake, []string{real, fake}, false},
		{"custom pools", custom, []string{real}, false},
		{"only virtual answers", fake, []string{fake, custom}, true},
		{"no other resolver", fake, nil, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			dialer := controlPlaneDialer(3 * time.Second)
			dialer.Resolver = nodeBypassTestResolver(test.initial)
			transport := directHTTPTransport()
			defer transport.CloseIdleConnections()
			transport.DialContext = updateDialContext(dialer, pools, func() []string {
				if test.initial == real {
					t.Error("retried working DNS")
				}
				return test.fallback
			})
			release, err := fetchAppRelease(context.Background(), &http.Client{Transport: transport, Timeout: 4 * time.Second}, endpoint)
			if test.wantFakeIP {
				if !errors.Is(err, errUpdateFakeIP) {
					t.Fatalf("expected FakeIP error, got %v", err)
				}
				return
			}
			if err != nil || release.Version != "1.6.4" || len(release.Assets) != 1 {
				t.Fatalf("release=%+v err=%v", release, err)
			}
		})
	}
}
