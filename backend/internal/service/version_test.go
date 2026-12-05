package service

import (
	"net/http"
	"testing"

	"github.com/ackwrap/ackrun/internal/model"
)

func TestBuildUpdateRequestAttemptsDefaultsToDirect(t *testing.T) {
	attempts, err := buildUpdateRequestAttempts(&model.UpdateSettingsResponse{}, "https://api.github.com/releases/latest")
	if err != nil {
		t.Fatal(err)
	}
	if len(attempts) != 1 || attempts[0].name != "direct" || attempts[0].url != "https://api.github.com/releases/latest" {
		t.Fatalf("default update attempts = %+v", attempts)
	}
	transport, ok := attempts[0].client.Transport.(*http.Transport)
	if !ok || transport.Proxy != nil {
		t.Fatalf("default update transport must bypass environment proxies: %#v", attempts[0].client.Transport)
	}
}

func TestBuildUpdateRequestAttemptsUsesMirrorAndFallback(t *testing.T) {
	attempts, err := buildUpdateRequestAttempts(&model.UpdateSettingsResponse{Acceleration: "custom", CustomMirrorURL: "https://mirror.example/"}, "https://github.com/ackwrap/release.zip")
	if err != nil {
		t.Fatalf("build attempts: %v", err)
	}
	if len(attempts) != 2 || attempts[0].url != "https://mirror.example/https://github.com/ackwrap/release.zip" || attempts[1].url != "https://github.com/ackwrap/release.zip" {
		t.Fatalf("unexpected attempts: %+v", attempts)
	}
}

func TestBuildUpdateRequestAttemptsUsesGHProxyVIPAndFallback(t *testing.T) {
	upstream := "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-google.srs"
	attempts, err := buildUpdateRequestAttempts(&model.UpdateSettingsResponse{Acceleration: "ghproxy_vip"}, upstream)
	if err != nil {
		t.Fatalf("build attempts: %v", err)
	}
	if len(attempts) != 2 || attempts[0].url != "https://ghproxy.vip/"+upstream || attempts[1].url != upstream {
		t.Fatalf("unexpected attempts: %+v", attempts)
	}
}

func TestCompareSingboxVersions(t *testing.T) {
	tests := []struct {
		left  string
		right string
		want  int
	}{
		{left: "1.13.13", right: "1.13.14", want: -1},
		{left: "1.13.14", right: "1.13.14", want: 0},
		{left: "1.14.0", right: "1.13.14", want: 1},
		{left: "2.0.0", right: "1.99.99", want: 1},
		{left: "1.13.14-beta.1", right: "1.13.14", want: -1},
	}
	for _, test := range tests {
		if got := compareSingboxVersions(test.left, test.right); got != test.want {
			t.Errorf("compareSingboxVersions(%q, %q) = %d, want %d", test.left, test.right, got, test.want)
		}
	}
}

func TestSingboxSupportsDNSIndependentCacheByMajorMinor(t *testing.T) {
	tests := []struct {
		version string
		want    bool
	}{
		{version: "1.13.14", want: true},
		{version: "1.14.0-alpha.45", want: false},
		{version: "1.14.0", want: false},
		{version: "2.0.0-beta.1", want: false},
		{version: "", want: true},
	}
	for _, test := range tests {
		if got := singboxSupportsDNSIndependentCache(test.version); got != test.want {
			t.Errorf("singboxSupportsDNSIndependentCache(%q) = %t, want %t", test.version, got, test.want)
		}
	}
}
