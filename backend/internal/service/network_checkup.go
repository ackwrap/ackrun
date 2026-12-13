package service

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	singservice "github.com/sagernet/sing/service"
)

const (
	checkupTotalTimeout  = 12 * time.Second
	checkupEgressTimeout = 6 * time.Second
	checkupTargetTimeout = 6 * time.Second
	checkupDNSTimeout    = 7 * time.Second
	checkupDNSProbeCount = 6
	checkupBodyLimit     = 64 << 10
	checkupTraceIPv4URL  = "https://1.1.1.1/cdn-cgi/trace"
	checkupTraceIPv6URL  = "https://[2606:4700:4700::1111]/cdn-cgi/trace"
	checkupDNSLeakBase   = "https://bash.ws"
	checkupDNSLeakSuffix = "bash.ws"
)

var (
	checkupDNSIDPattern   = regexp.MustCompile(`^[a-zA-Z0-9]{1,63}$`)
	checkupCountryPattern = regexp.MustCompile(`^[A-Za-z]{2}$`)
	checkupColoPattern    = regexp.MustCompile(`^[A-Z]{3}$`)
)

type checkupTargetSpec struct {
	ID      string
	Name    string
	URL     string
	CFTrace bool
}

type checkupLookupFunc func(ctx context.Context, domain string) error

type networkCheckupConfig struct {
	traceIPv4URL   string
	traceIPv6URL   string
	dnsLeakBaseURL string
	dnsLeakSuffix  string
	dnsLookup      checkupLookupFunc
	targets        []checkupTargetSpec
	tlsConfig      *tls.Config
}

func defaultNetworkCheckupConfig() networkCheckupConfig {
	return networkCheckupConfig{
		traceIPv4URL:   checkupTraceIPv4URL,
		traceIPv6URL:   checkupTraceIPv6URL,
		dnsLeakBaseURL: checkupDNSLeakBase,
		dnsLeakSuffix:  checkupDNSLeakSuffix,
		targets: []checkupTargetSpec{
			{ID: "cloudflare", Name: "Cloudflare", URL: "https://www.cloudflare.com/cdn-cgi/trace", CFTrace: true},
			{ID: "google", Name: "Google", URL: "https://www.gstatic.com/generate_204"},
			{ID: "github", Name: "GitHub", URL: "https://github.com/robots.txt"},
			{ID: "chatgpt", Name: "ChatGPT", URL: "https://chatgpt.com/cdn-cgi/trace", CFTrace: true},
			{ID: "claude_web", Name: "Claude Web", URL: "https://claude.ai/cdn-cgi/trace", CFTrace: true},
			{ID: "claude_api", Name: "Claude API", URL: "https://api.anthropic.com/cdn-cgi/trace", CFTrace: true},
		},
	}
}

type checkupDialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

// NetworkCheckup runs a bounded, on-demand set of host/core egress, DNS leak
// authority, and staged target reachability probes. Never run on a background timer.
func (svc *RuntimeService) NetworkCheckup(ctx context.Context) (*model.NetworkCheckupResponse, error) {
	return svc.runNetworkCheckup(ctx, defaultNetworkCheckupConfig())
}

func (svc *RuntimeService) runNetworkCheckup(ctx context.Context, cfg networkCheckupConfig) (*model.NetworkCheckupResponse, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	core, err := svc.singbox.checkupCore()
	if err != nil {
		return nil, err
	}
	parent := ctx
	if core != nil {
		var stop func()
		parent, stop = mergeProbeContext(core.ctx, ctx)
		defer stop()
	}
	checkupCtx, cancel := context.WithTimeout(parent, checkupTotalTimeout)
	defer cancel()

	resp := &model.NetworkCheckupResponse{
		CheckedAt: time.Now().UnixMilli(),
		ProbePath: "direct",
	}
	if svc.store != nil {
		resp.ProxyMode = svc.store.GetProxyMode()
		resp.InboundMode = svc.store.GetInboundMode()
	}

	fallbackDirectDialer := controlPlaneDialer(5 * time.Second)
	directDial := fallbackDirectDialer.DialContext
	primaryDial := directDial
	var coreOutboundTag string
	var coreDNSRouter adapter.DNSRouter

	if core != nil {
		resp.CoreRunning = true
		coreDNSRouter = singservice.FromContext[adapter.DNSRouter](core.ctx)
		// Pin the selected member for all samples. Never silently substitute
		// the host dialer for an unavailable or blocked default outbound.
		outbound, useCoreDefault := selectCheckupOutbound(core.Outbound(), resp.ProxyMode)
		if outbound == nil {
			return nil, ErrCoreNotReady
		}
		if useCoreDefault {
			resp.ProbePath = "core_default"
			// Prefer the core's direct outbound so TUN auto_detect_interface /
			// routing_mark bypasses tun-in without polluting Traffic Insights.
			if directOut, ok := core.Outbound().Outbound("direct"); ok {
				if directLeaf := unwrapOutbound(directOut); directLeaf != nil && directLeaf.Type() == C.TypeDirect {
					directDial = func(dialCtx context.Context, _ string, addr string) (net.Conn, error) {
						return directLeaf.DialContext(dialCtx, N.NetworkTCP, M.ParseSocksaddr(addr))
					}
				}
			}
		}
		coreOutboundTag = outbound.Tag()
		primaryDial = func(dialCtx context.Context, _ string, addr string) (net.Conn, error) {
			return outbound.DialContext(dialCtx, N.NetworkTCP, M.ParseSocksaddr(addr))
		}
	}

	primaryClient := newCheckupHTTPClient(checkupCtx, primaryDial, cfg.tlsConfig)
	defer primaryClient.CloseIdleConnections()

	var directClient *http.Client
	if resp.ProbePath == "core_default" {
		directClient = newCheckupHTTPClient(checkupCtx, directDial, cfg.tlsConfig)
		defer directClient.CloseIdleConnections()
	}

	lookupFn := cfg.dnsLookup
	if lookupFn == nil {
		if coreDNSRouter != nil {
			lookupFn = func(lookupCtx context.Context, domain string) error {
				_, err := coreDNSRouter.Lookup(lookupCtx, domain, adapter.DNSQueryOptions{DisableCache: true})
				return err
			}
		} else if core == nil {
			lookupFn = func(lookupCtx context.Context, domain string) error {
				_, err := net.DefaultResolver.LookupIPAddr(lookupCtx, domain)
				return err
			}
		} else if cfg.dnsLeakBaseURL != "" {
			return nil, ErrCoreNotReady
		}
	}

	var (
		egress       model.NetworkCheckupEgress
		directEgress *model.NetworkCheckupEgress
		resolvers    []model.NetworkCheckupDNSResolver
		dnsErr       string
		targets      = make([]model.NetworkCheckupTarget, len(cfg.targets))
		wg           sync.WaitGroup
	)

	wg.Add(1)
	go func() {
		defer wg.Done()
		egress = probeCheckupEgress(checkupCtx, primaryClient, cfg.traceIPv4URL, cfg.traceIPv6URL, coreOutboundTag)
	}()

	if directClient != nil {
		wg.Add(1)
		go func() {
			defer wg.Done()
			direct := probeCheckupEgress(checkupCtx, directClient, cfg.traceIPv4URL, cfg.traceIPv6URL, "direct")
			directEgress = &direct
		}()
	}

	if cfg.dnsLeakBaseURL != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			var err error
			resolvers, err = probeDNSLeakResolvers(checkupCtx, primaryClient, cfg.dnsLeakBaseURL, cfg.dnsLeakSuffix, lookupFn)
			if err != nil {
				dnsErr = summarizeCheckupError(err)
			}
		}()
	}

	for i, spec := range cfg.targets {
		wg.Add(1)
		go func(idx int, target checkupTargetSpec) {
			defer wg.Done()
			targets[idx] = probeCheckupTarget(checkupCtx, primaryClient, target)
		}(i, spec)
	}

	wg.Wait()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if current, err := svc.singbox.checkupCore(); err != nil || current != core || (core != nil && core.ctx.Err() != nil) {
		return nil, ErrCoreNotReady
	}

	resp.Egress = egress
	resp.DirectEgress = directEgress
	resp.Resolvers = resolvers
	resp.DNSError = dnsErr
	resp.Targets = targets

	logging.Info("runtime.network_checkup", "Completed network checkup: core_running=%t path=%s egress_available=%t resolvers=%d targets=%d",
		resp.CoreRunning, resp.ProbePath, resp.Egress.Available, len(resp.Resolvers), len(resp.Targets))
	return resp, nil
}

const maxCheckupOutboundDepth = 16

func unwrapOutbound(outbound adapter.Outbound) adapter.Outbound {
	seen := make(map[string]struct{}, 4)
	for depth := 0; outbound != nil && depth < maxCheckupOutboundDepth; depth++ {
		group, ok := outbound.(adapter.OutboundGroup)
		if !ok {
			return outbound
		}
		if tag := outbound.Tag(); tag != "" {
			if _, dup := seen[tag]; dup {
				return nil
			}
			seen[tag] = struct{}{}
		}
		outbound = group.Selected(N.NetworkTCP)
	}
	if _, isGroup := outbound.(adapter.OutboundGroup); isGroup {
		return nil
	}
	return outbound
}

func isCheckupOutboundValid(outbound adapter.Outbound) bool {
	return outbound != nil && outbound.Type() != C.TypeBlock && outbound.Type() != C.TypeDNS
}

func isUsableProxyOutbound(outbound adapter.Outbound) bool {
	return isCheckupOutboundValid(outbound) && outbound.Type() != C.TypeDirect
}

func selectCheckupOutbound(manager adapter.OutboundManager, proxyMode string) (adapter.Outbound, bool) {
	if manager == nil {
		return nil, false
	}
	root := manager.Default()
	defaultLeaf := unwrapOutbound(root)
	if !isCheckupOutboundValid(defaultLeaf) {
		return nil, false
	}
	// Only the generated rule-mode direct catch-all needs a separate primary
	// selector. A direct selection in "proxy" is intentional, even if other
	// groups have usable members.
	if proxyMode == "rule" && root.Tag() == SystemGlobalDirectRouteRuleName && defaultLeaf.Type() == C.TypeDirect {
		if primary, ok := manager.Outbound("proxy"); ok {
			leaf := unwrapOutbound(primary)
			if !isCheckupOutboundValid(leaf) {
				return nil, false
			}
			return leaf, isUsableProxyOutbound(leaf)
		}
	}
	return defaultLeaf, isUsableProxyOutbound(defaultLeaf)
}

// Only a fully stopped core permits a host-only check. A restart also has
// a short interval with no instance, while lifecycleMu is held.
func (svc *SingboxService) checkupCore() (*embeddedLibraryInstance, error) {
	if svc == nil {
		return nil, nil
	}
	if !svc.lifecycleMu.TryLock() {
		return nil, ErrCoreNotReady
	}
	defer svc.lifecycleMu.Unlock()
	svc.mu.Lock()
	defer svc.mu.Unlock()
	if svc.closing.Load() {
		return nil, ErrCoreNotReady
	}
	if svc.embeddedRun == nil {
		return nil, nil
	}
	run := svc.readyEmbeddedRunLocked()
	if run == nil {
		return nil, ErrCoreNotReady
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok || core.Box == nil || core.Outbound() == nil {
		return nil, ErrCoreNotReady
	}
	return core, nil
}

func newCheckupHTTPClient(parent context.Context, dial checkupDialFunc, tlsCfg *tls.Config) *http.Client {
	transport := &http.Transport{
		// Transport may keep a dial alive independently of its request.
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if err := parent.Err(); err != nil {
				return nil, err
			}
			ctx, stop := mergeProbeContext(ctx, parent)
			defer stop()
			return dial(ctx, network, addr)
		},
		DisableKeepAlives:     true,
		TLSHandshakeTimeout:   5 * time.Second,
		ResponseHeaderTimeout: 5 * time.Second,
		ForceAttemptHTTP2:     false,
	}
	if tlsCfg != nil {
		transport.TLSClientConfig = tlsCfg.Clone()
	}
	return &http.Client{
		Transport: transport,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

func probeDNSLeakResolvers(parent context.Context, client *http.Client, baseURL, suffix string, lookup checkupLookupFunc) ([]model.NetworkCheckupDNSResolver, error) {
	ctx, cancel := context.WithTimeout(parent, checkupDNSTimeout)
	defer cancel()

	idBody, err := readCheckupBody(ctx, client, strings.TrimRight(baseURL, "/")+"/id")
	if err != nil {
		return nil, err
	}
	sessionID := strings.TrimSpace(string(idBody))
	if !checkupDNSIDPattern.MatchString(sessionID) {
		return nil, errors.New("dns_session_invalid")
	}

	if suffix == "" {
		suffix = checkupDNSLeakSuffix
	}
	var answered atomic.Bool
	var wg sync.WaitGroup
	for i := 0; i < checkupDNSProbeCount; i++ {
		name := randomCheckupToken() + "." + sessionID + "." + suffix
		wg.Add(1)
		go func(domain string) {
			defer wg.Done()
			lookupCtx, lookupCancel := context.WithTimeout(ctx, 2500*time.Millisecond)
			defer lookupCancel()
			if lookup(lookupCtx, domain) == nil {
				answered.Store(true)
			}
		}(name)
	}
	wg.Wait()
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	resultBody, err := readCheckupBody(ctx, client, strings.TrimRight(baseURL, "/")+"/dnsleak/test/"+sessionID+"?json=2")
	if err != nil {
		return nil, err
	}
	// A negative answer can still reach the authority. Prefer its actual
	// observations, and distinguish an empty report from failed lookups.
	resolvers, err := parseDNSLeakResolvers(resultBody)
	if err != nil || len(resolvers) != 0 {
		return resolvers, err
	}
	if !answered.Load() {
		return nil, errors.New("dns_failed")
	}
	return nil, errors.New("dns_no_resolvers")
}

func parseDNSLeakResolvers(data []byte) ([]model.NetworkCheckupDNSResolver, error) {
	var rows []struct {
		IP      string `json:"ip"`
		Country string `json:"country"`
		ASN     any    `json:"asn"`
		Org     string `json:"org"`
		Type    string `json:"type"`
	}
	if err := json.Unmarshal(data, &rows); err != nil || len(rows) > 128 {
		return nil, errors.New("dns_response_invalid")
	}
	seen := make(map[string]struct{}, len(rows))
	resolvers := make([]model.NetworkCheckupDNSResolver, 0, len(rows))
	for _, row := range rows {
		if row.Type != "dns" {
			continue
		}
		addr, err := netip.ParseAddr(strings.TrimSpace(row.IP))
		if err != nil || !addr.IsGlobalUnicast() || addr.IsPrivate() {
			continue
		}
		ip := addr.Unmap().String()
		if _, dup := seen[ip]; dup {
			continue
		}
		seen[ip] = struct{}{}
		country := strings.ToUpper(strings.TrimSpace(row.Country))
		if !checkupCountryPattern.MatchString(country) {
			country = ""
		}
		org := strings.TrimSpace(row.Org)
		if org == "" {
			switch asn := row.ASN.(type) {
			case string:
				org = strings.TrimSpace(asn)
			case float64:
				org = fmt.Sprint(asn)
			}
		}
		if len(org) > 160 {
			org = org[:160]
		}
		resolvers = append(resolvers, model.NetworkCheckupDNSResolver{
			IP:           ip,
			Country:      country,
			Organization: org,
		})
	}
	return resolvers, nil
}

func randomCheckupToken() string {
	var b [6]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func readCheckupBody(ctx context.Context, client *http.Client, targetURL string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, targetURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Ackwrap-Checkup/1.0")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("http_%d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, checkupBodyLimit+1))
	if err != nil {
		return nil, err
	}
	if len(body) > checkupBodyLimit {
		return nil, errors.New("response_too_large")
	}
	return body, nil
}

type cfTraceSample struct {
	IP   string
	Loc  string
	Colo string
	Warp string
	HTTP string
	TLS  string
}

func probeCheckupEgress(ctx context.Context, client *http.Client, ipv4URL, ipv6URL, outboundTag string) model.NetworkCheckupEgress {
	result := model.NetworkCheckupEgress{Outbound: outboundTag}
	var (
		v4Sample cfTraceSample
		v6Sample cfTraceSample
		v4Err    error
		v6Err    error
		wg       sync.WaitGroup
	)
	if ipv4URL != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			v4Sample, v4Err = fetchCFTrace(ctx, client, ipv4URL, false)
		}()
	}
	if ipv6URL != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			v6Sample, v6Err = fetchCFTrace(ctx, client, ipv6URL, true)
		}()
	}
	wg.Wait()

	if v4Err == nil && v4Sample.IP != "" {
		result.IPv4 = v4Sample.IP
		result.Country = v4Sample.Loc
		result.Colo = v4Sample.Colo
		result.Warp = v4Sample.Warp
		result.Available = true
	}
	if v6Err != nil {
		result.IPv6Error = summarizeCheckupError(v6Err)
	} else if v6Sample.IP != "" {
		result.IPv6 = v6Sample.IP
		if !result.Available {
			result.Country = v6Sample.Loc
			result.Colo = v6Sample.Colo
			result.Warp = v6Sample.Warp
			result.Available = true
		}
	}
	if !result.Available {
		if v4Err != nil {
			result.Error = summarizeCheckupError(v4Err)
		} else if v6Err != nil {
			result.Error = summarizeCheckupError(v6Err)
		} else {
			result.Error = "egress_unavailable"
		}
	}
	return result
}

func fetchCFTrace(parent context.Context, client *http.Client, targetURL string, wantIPv6 bool) (cfTraceSample, error) {
	ctx, cancel := context.WithTimeout(parent, checkupEgressTimeout)
	defer cancel()
	body, err := readCheckupBody(ctx, client, targetURL)
	if err != nil {
		return cfTraceSample{}, err
	}
	sample := parseCFTrace(string(body))
	addr, err := netip.ParseAddr(sample.IP)
	if err != nil {
		return cfTraceSample{}, errors.New("invalid_ip")
	}
	if wantIPv6 && !addr.Is6() {
		return cfTraceSample{}, errors.New("ipv6_mismatch")
	}
	if !wantIPv6 && !addr.Is4() {
		return cfTraceSample{}, errors.New("ipv4_mismatch")
	}
	sample.IP = addr.String()
	return sample, nil
}

func parseCFTrace(body string) cfTraceSample {
	var sample cfTraceSample
	scanner := bufio.NewScanner(strings.NewReader(body))
	for scanner.Scan() {
		key, value, ok := strings.Cut(strings.TrimSpace(scanner.Text()), "=")
		if !ok {
			continue
		}
		value = strings.TrimSpace(value)
		switch key {
		case "ip":
			sample.IP = value
		case "loc":
			if checkupCountryPattern.MatchString(value) {
				sample.Loc = strings.ToUpper(value)
			}
		case "colo":
			if checkupColoPattern.MatchString(value) {
				sample.Colo = value
			}
		case "warp":
			sample.Warp = value
		case "http":
			sample.HTTP = value
		case "tls":
			sample.TLS = value
		}
	}
	return sample
}

func probeCheckupTarget(parent context.Context, client *http.Client, spec checkupTargetSpec) model.NetworkCheckupTarget {
	parsedURL, _ := url.Parse(spec.URL)
	host := ""
	if parsedURL != nil {
		host = parsedURL.Hostname()
	}
	result := model.NetworkCheckupTarget{
		ID:    spec.ID,
		Name:  spec.Name,
		Host:  host,
		State: "failed",
		Stage: "connection",
	}

	ctx, cancel := context.WithTimeout(parent, checkupTargetTimeout)
	defer cancel()

	var stage atomic.Value
	stage.Store("connection")
	trace := &httptrace.ClientTrace{
		DNSStart: func(httptrace.DNSStartInfo) {
			stage.Store("dns")
		},
		DNSDone: func(info httptrace.DNSDoneInfo) {
			if info.Err == nil {
				stage.Store("connection")
			}
		},
		ConnectStart: func(_, _ string) {
			stage.Store("connection")
		},
		TLSHandshakeStart: func() {
			stage.Store("tls")
		},
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			if err == nil {
				stage.Store("response")
			}
		},
		GotFirstResponseByte: func() {
			stage.Store("response")
		},
	}

	req, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), http.MethodGet, spec.URL, nil)
	if err != nil {
		result.Error = summarizeCheckupError(err)
		return result
	}
	req.Header.Set("User-Agent", "Ackwrap-Checkup/1.0")

	started := time.Now()
	resp, err := client.Do(req)
	result.DurationMs = max(time.Since(started).Milliseconds(), 1)
	if err != nil {
		result.Stage = classifyCheckupStage(err, stage.Load().(string))
		result.Error = summarizeCheckupError(err)
		return result
	}
	defer resp.Body.Close()

	result.Stage = "response"
	result.HTTPStatus = resp.StatusCode
	switch {
	case resp.StatusCode >= 200 && resp.StatusCode < 400:
		var body []byte
		if spec.CFTrace && resp.StatusCode == http.StatusOK {
			body, err = io.ReadAll(io.LimitReader(resp.Body, checkupBodyLimit+1))
			if err == nil && len(body) > checkupBodyLimit {
				err = errors.New("response_too_large")
			}
		} else {
			_, err = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		}
		result.DurationMs = max(time.Since(started).Milliseconds(), 1)
		if err != nil {
			result.Error = summarizeCheckupError(err)
			return result
		}
		result.State = "ok"
		if len(body) > 0 {
			parsed := parseCFTrace(string(body))
			if addr, err := netip.ParseAddr(parsed.IP); err == nil {
				result.ObservedIP = addr.String()
			}
			result.Country = parsed.Loc
			result.Colo = parsed.Colo
			if parsed.HTTP != "" || parsed.TLS != "" {
				result.Protocol = strings.TrimSpace(strings.Join([]string{parsed.HTTP, parsed.TLS}, " · "))
			}
		}
	case resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusUnavailableForLegalReasons:
		result.State = "blocked"
		result.Error = fmt.Sprintf("http_%d", resp.StatusCode)
	default:
		result.State = "failed"
		result.Error = fmt.Sprintf("http_%d", resp.StatusCode)
	}
	return result
}

func classifyCheckupStage(err error, observed string) string {
	if err == nil {
		return "response"
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		return "dns"
	}
	var certErr x509.CertificateInvalidError
	var unknownAuth x509.UnknownAuthorityError
	var hostErr x509.HostnameError
	var recordErr tls.RecordHeaderError
	if errors.As(err, &certErr) || errors.As(err, &unknownAuth) || errors.As(err, &hostErr) || errors.As(err, &recordErr) {
		return "tls"
	}
	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "no such host") || strings.Contains(msg, "lookup "):
		return "dns"
	case strings.Contains(msg, "tls:") || strings.Contains(msg, "x509:") || strings.Contains(msg, "handshake"):
		return "tls"
	}
	if observed != "" {
		return observed
	}
	return "connection"
}

func summarizeCheckupError(err error) string {
	if err == nil {
		return ""
	}
	switch err.Error() {
	case "dns_session_invalid", "dns_response_invalid", "dns_no_resolvers", "dns_failed", "response_too_large", "invalid_ip", "ipv4_mismatch", "ipv6_mismatch":
		return err.Error()
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	if errors.Is(err, context.Canceled) {
		return "cancelled"
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return "timeout"
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		return "dns_failed"
	}
	var certErr x509.CertificateInvalidError
	var unknownAuth x509.UnknownAuthorityError
	var hostErr x509.HostnameError
	if errors.As(err, &certErr) || errors.As(err, &unknownAuth) || errors.As(err, &hostErr) {
		return "tls_certificate"
	}
	msg := strings.ToLower(err.Error())
	switch {
	case errors.Is(err, syscall.EAFNOSUPPORT), errors.Is(err, syscall.Errno(10047)), // Windows WSAEAFNOSUPPORT
		strings.Contains(msg, "address family not supported"), strings.Contains(msg, "address family incompatible"), strings.Contains(msg, "ipv6 is not supported"):
		return "unsupported_address_family"
	case strings.Contains(msg, "tls:") || strings.Contains(msg, "x509:") || strings.Contains(msg, "handshake"):
		return "tls_handshake"
	case strings.Contains(msg, "connection refused"):
		return "connection_refused"
	case strings.Contains(msg, "connection reset"):
		return "connection_reset"
	case strings.Contains(msg, "eof"):
		return "connection_closed"
	case strings.Contains(msg, "unreachable"):
		return "network_unreachable"
	default:
		return "request_failed"
	}
}
