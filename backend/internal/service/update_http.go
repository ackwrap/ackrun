package service

import (
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

type updateRequestAttempt struct {
	name   string
	url    string
	client *http.Client
}

func buildUpdateRequestAttempts(settings *model.UpdateSettingsResponse, rawURL string) ([]updateRequestAttempt, error) {
	direct := &http.Client{Timeout: 30 * time.Second, Transport: directHTTPTransport()}
	if settings == nil {
		return []updateRequestAttempt{{name: "direct", url: rawURL, client: direct}}, nil
	}
	switch settings.Acceleration {
	case "ghproxy":
		return []updateRequestAttempt{
			{name: "ghproxy", url: "https://gh-proxy.com/" + rawURL, client: direct},
			{name: "direct_fallback", url: rawURL, client: direct},
		}, nil
	case "ghproxy_vip":
		return []updateRequestAttempt{
			{name: "ghproxy_vip", url: "https://ghproxy.vip/" + rawURL, client: direct},
			{name: "direct_fallback", url: rawURL, client: direct},
		}, nil
	case "ghfast":
		return []updateRequestAttempt{
			{name: "ghfast", url: "https://ghfast.top/" + rawURL, client: direct},
			{name: "direct_fallback", url: rawURL, client: direct},
		}, nil
	case "custom":
		mirror := strings.TrimRight(strings.TrimSpace(settings.CustomMirrorURL), "/")
		if mirror == "" {
			return nil, fmt.Errorf("Custom Mirror URL is empty, please go to settings page check")
		}
		return []updateRequestAttempt{
			{name: "custom_mirror", url: mirror + "/" + rawURL, client: direct},
			{name: "direct_fallback", url: rawURL, client: direct},
		}, nil
	default:
		return []updateRequestAttempt{{name: "direct", url: rawURL, client: direct}}, nil
	}
}

// buildGitHubDownloadAttempts keeps the official URL as the canonical source
// while trying the configured accelerator and the remaining built-in mirrors.
func buildGitHubDownloadAttempts(settings *model.UpdateSettingsResponse, rawURL string) []updateRequestAttempt {
	direct := &http.Client{Timeout: generatedGeoRuleSetAttemptTimeout, Transport: directHTTPTransport()}
	attempts := make([]updateRequestAttempt, 0, 8)
	seen := make(map[string]bool)
	appendAttempt := func(attempt updateRequestAttempt) {
		key := attempt.url
		if attempt.url == "" || seen[key] {
			return
		}
		seen[key] = true
		attempts = append(attempts, attempt)
	}

	isGitHubURL := isGitHubFileURL(rawURL)
	if isGitHubURL || (settings != nil && settings.Acceleration == "custom") {
		if preferred, err := buildUpdateRequestAttempts(settings, rawURL); err == nil {
			for _, attempt := range preferred {
				if attempt.url == rawURL {
					continue
				}
				client := *attempt.client
				client.Timeout = generatedGeoRuleSetAttemptTimeout
				attempt.client = &client
				appendAttempt(attempt)
			}
		}
	}
	if isGitHubURL {
		appendAttempt(updateRequestAttempt{name: "ghproxy", url: "https://gh-proxy.com/" + rawURL, client: direct})
		appendAttempt(updateRequestAttempt{name: "ghfast", url: "https://ghfast.top/" + rawURL, client: direct})
		appendAttempt(updateRequestAttempt{name: "ghproxy_vip", url: "https://ghproxy.vip/" + rawURL, client: direct})
	}
	appendAttempt(updateRequestAttempt{name: "official_direct", url: rawURL, client: direct})
	return attempts
}

func isGitHubFileURL(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Scheme != "https" {
		return false
	}
	switch strings.ToLower(parsed.Hostname()) {
	case "raw.githubusercontent.com", "github.com", "api.github.com":
		return true
	default:
		return false
	}
}

func directHTTPTransport() *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	// These transports belong to one short-lived operation, and the
	// protected resolver and proxy selection can change between operations.
	transport.DisableKeepAlives = true
	transport.Proxy = nil
	dialer := controlPlaneDialer(30 * time.Second)
	transport.DialContext = dialer.DialContext
	return transport
}
