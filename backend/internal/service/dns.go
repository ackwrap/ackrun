package service

import (
	"database/sql"
	"errors"
	"fmt"
	"net/netip"
	"strings"
	"sync"
	"unicode/utf8"

	"github.com/ackwrap/ackrun/internal/logging"
	"github.com/ackwrap/ackrun/internal/model"
	"github.com/ackwrap/ackrun/internal/paths"
	"github.com/ackwrap/ackrun/internal/store"
)

type DNSService struct {
	store           *store.Store
	paths           *paths.Paths
	geoRules        *RouteRuleService
	readCoreVersion func() string
	cacheMu         sync.Mutex
}

var (
	ErrDNSHostNotFound       = errors.New("DNS Hosts mapping not found")
	ErrDNSHostDomainConflict = errors.New("The domain is already mapped in DNS Hosts")
	ErrDNSHostInvalid        = errors.New("DNS Hosts Configuration Invalid")
)

func NewDNSService(s *store.Store, p *paths.Paths) *DNSService {
	return &DNSService{store: s, paths: p}
}

func (svc *DNSService) SetRuleSetContentService(rules *RouteRuleService) {
	svc.geoRules = rules
}

func validateDNSServerRequest(req *model.DNSServerRequest) error {
	if req == nil {
		return fmt.Errorf("DNS Server request cannot be empty")
	}
	if req.ServerType == "fakeip" {
		return fmt.Errorf("FakeIP Server is managed automatically by DNS mode and cannot be created or updated manually")
	}
	if !store.SupportedDNSServerType(req.ServerType) {
		return fmt.Errorf("Unsupported DNS Server type: %s", req.ServerType)
	}
	if store.RemoteDNSServerType(req.ServerType) && !store.UsableRealDNSServer(req.ServerType, req.Address) {
		return fmt.Errorf("DNS Server %s  Address invalid", req.Tag)
	}
	if err := validateDNSServerDetour(req.Detour); err != nil {
		return err
	}
	return validateDNSServerOptions(req.Options)
}

func validateDNSServerDetour(detour string) error {
	if detour != strings.TrimSpace(detour) {
		return fmt.Errorf("DNS Server detour contains invalid spaces")
	}
	if detour == "block" || detour == "reject" {
		return fmt.Errorf("DNS server detour cannot be %s", detour)
	}
	return nil
}

func validateDNSServerOptions(options map[string]interface{}) error {
	for key := range options {
		switch key {
		case "tag", "type", "server", "server_port", "path", "detour", "domain_resolver", "domain_strategy", "strategy", "client_subnet", "address_resolver", "address_strategy":
			return fmt.Errorf("DNS server options cannot override the managed field %s", key)
		}
	}
	return nil
}

// DNS Servers

func (svc *DNSService) ListDNSServers() ([]model.DNSServer, error) {
	return svc.store.ListDNSServers()
}

func (svc *DNSService) GetDNSServer(id int64) (*model.DNSServer, error) {
	return svc.store.GetDNSServer(id)
}

func (svc *DNSService) CreateDNSServer(req *model.DNSServerRequest) (*model.DNSServer, error) {
	if err := validateDNSServerRequest(req); err != nil {
		return nil, err
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	server, err := svc.store.CreateDNSServerWithDefaultLocalRule(req)
	if err != nil {
		logging.Error("dns.server.create", "Failed to create DNS Server or default real IP exception: %v", err)
		return nil, err
	}
	return server, nil
}

func (svc *DNSService) UpdateDNSServer(id int64, req *model.DNSServerRequest) error {
	if req == nil {
		return fmt.Errorf("DNS Server request cannot be empty")
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	svc.cacheMu.Lock()
	defer svc.cacheMu.Unlock()
	if err := validateDNSServerRequest(req); err != nil {
		return err
	}
	current, err := svc.store.GetDNSServer(id)
	if err != nil {
		return err
	}
	settings, err := svc.store.GetDNSGlobalSettings()
	if err != nil {
		return fmt.Errorf("Reading DNS global settings failed: %w", err)
	}
	if settings.ProxyFinal == current.Tag && (req.Tag != current.Tag || !req.Enabled || !isStrategyDNSRemoteType(req.ServerType)) {
		return fmt.Errorf("Change the proxy DNS final server before modifying DNS server %s", current.Tag)
	}
	return svc.store.UpdateDNSServerWithDefaultLocalRule(id, req)
}

func (svc *DNSService) DeleteDNSServer(id int64) error {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	svc.cacheMu.Lock()
	defer svc.cacheMu.Unlock()
	server, err := svc.store.GetDNSServer(id)
	if err != nil {
		return err
	}
	settings, err := svc.store.GetDNSGlobalSettings()
	if err != nil {
		return fmt.Errorf("Reading DNS global settings failed: %w", err)
	}
	if settings.ProxyFinal == server.Tag {
		return fmt.Errorf("Change the proxy DNS final server before modifying DNS server %s", server.Tag)
	}
	return svc.store.DeleteDNSServer(id)
}

func (svc *DNSService) ReorderDNSServers(ids []int64) error {
	if len(ids) == 0 {
		return fmt.Errorf("DNS Server ID cannot be empty")
	}
	seen := make(map[int64]bool, len(ids))
	for _, id := range ids {
		if id <= 0 || seen[id] {
			return fmt.Errorf("DNS Server ID invalid or duplicate")
		}
		seen[id] = true
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	logging.Info("dns.server.reorder", "Adjustments %d  Order of a DNS Server", len(ids))
	return svc.store.ReorderDNSServers(ids)
}

// DNS Hosts

func (svc *DNSService) ListDNSHosts() ([]model.DNSHost, error) {
	logging.Info("dns.host.list", "listing DNS Hosts mappings")
	return svc.store.ListDNSHosts()
}

func (svc *DNSService) GetDNSHost(id int64) (*model.DNSHost, error) {
	item, err := svc.store.GetDNSHost(id)
	if err != nil {
		return nil, err
	}
	if item == nil {
		return nil, ErrDNSHostNotFound
	}
	return item, nil
}

func (svc *DNSService) CreateDNSHost(req *model.DNSHostRequest) (*model.DNSHost, error) {
	if err := normalizeDNSHostRequest(req); err != nil {
		return nil, err
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	logging.Info("dns.host.create", "creating DNS Hosts mapping")
	item, err := svc.store.CreateDNSHost(req)
	return item, normalizeDNSHostStoreError(err)
}

func (svc *DNSService) UpdateDNSHost(id int64, req *model.DNSHostRequest) (*model.DNSHost, error) {
	if err := normalizeDNSHostRequest(req); err != nil {
		return nil, err
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	logging.Info("dns.host.update", "updating DNS Hosts mapping: %d", id)
	item, err := svc.store.UpdateDNSHost(id, req)
	return item, normalizeDNSHostStoreError(err)
}

func (svc *DNSService) DeleteDNSHost(id int64) error {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	logging.Info("dns.host.delete", "deleting DNS Hosts mapping: %d", id)
	return normalizeDNSHostStoreError(svc.store.DeleteDNSHost(id))
}

func normalizeDNSHostRequest(req *model.DNSHostRequest) error {
	if req == nil {
		return fmt.Errorf("%w: Request cannot be empty", ErrDNSHostInvalid)
	}
	domain := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(req.Domain)), ".")
	if !validDNSHostDomain(domain) {
		return fmt.Errorf("%w: Domain name invalid, only exact domain name or pennycode domain name supported", ErrDNSHostInvalid)
	}
	if len(req.Addresses) == 0 || len(req.Addresses) > 16 {
		return fmt.Errorf("%w: The number of addresses must be between 1 and 16", ErrDNSHostInvalid)
	}
	addresses := make([]string, 0, len(req.Addresses))
	seen := make(map[netip.Addr]bool, len(req.Addresses))
	for _, value := range req.Addresses {
		address, err := netip.ParseAddr(strings.TrimSpace(value))
		if err != nil || address.Zone() != "" {
			return fmt.Errorf("%w Address %q Not a valid IPv4 or IPv6", ErrDNSHostInvalid, strings.TrimSpace(value))
		}
		address = address.Unmap()
		if !seen[address] {
			seen[address] = true
			addresses = append(addresses, address.String())
		}
	}
	comment := strings.TrimSpace(req.Comment)
	if utf8.RuneCountInString(comment) > 200 {
		return fmt.Errorf("%w: Remarks cannot exceed 200 characters", ErrDNSHostInvalid)
	}
	req.Domain = domain
	req.Addresses = addresses
	req.Comment = comment
	return nil
}

func validDNSHostDomain(domain string) bool {
	if len(domain) == 0 || len(domain) > 253 {
		return false
	}
	for _, label := range strings.Split(domain, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, char := range label {
			if (char < 'a' || char > 'z') && (char < '0' || char > '9') && char != '-' {
				return false
			}
		}
	}
	return true
}

func normalizeDNSHostStoreError(err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, sql.ErrNoRows) {
		return ErrDNSHostNotFound
	}
	message := strings.ToLower(err.Error())
	if strings.Contains(message, "unique constraint") && strings.Contains(message, "dns_hosts.domain") {
		return ErrDNSHostDomainConflict
	}
	return err
}

// DNS Rules

func (svc *DNSService) ListDNSRules() ([]model.DNSRule, error) {
	return svc.store.ListDNSRules()
}

func (svc *DNSService) GetDNSRule(id int64) (*model.DNSRule, error) {
	return svc.store.GetDNSRule(id)
}

func (svc *DNSService) CreateDNSRule(req *model.DNSRuleRequest) (*model.DNSRule, error) {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	if err := svc.validateDNSRuleRequest(req); err != nil {
		return nil, err
	}
	rule, err := svc.store.CreateDNSRule(req)
	if err == nil && svc.geoRules != nil {
		svc.geoRules.ScheduleGeoRules()
	}
	return rule, err
}

func (svc *DNSService) UpdateDNSRule(id int64, req *model.DNSRuleRequest) error {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	if err := svc.validateDNSRuleRequest(req); err != nil {
		return err
	}
	if err := svc.store.UpdateDNSRule(id, req); err != nil {
		return err
	}
	if svc.geoRules != nil {
		svc.geoRules.ScheduleGeoRules()
	}
	return nil
}

func (svc *DNSService) validateDNSRuleRequest(req *model.DNSRuleRequest) error {
	if req == nil {
		return fmt.Errorf("DNS rule request cannot be empty")
	}
	if dnsRuleHasOutboundCondition(req.Conditions) {
		return fmt.Errorf("DNS rules no longer support outbound conditions, please configure the genuine query exit via DNS Server")
	}
	if err := svc.rejectFakeIPServerReference(req.Server); err != nil {
		return err
	}
	values := dnsRuleStringConditions(req.Conditions, "geosite")
	if len(values) > 0 {
		rules := svc.geoRules
		if rules == nil {
			rules = NewRouteRuleService(svc.store, svc.paths, nil)
		}
		if handled, err := rules.validateLoyalsoldierCategories("geosite", values); handled {
			return err
		}
	}
	return nil
}

func (svc *DNSService) rejectFakeIPServerReference(tag string) error {
	if tag == "fakeip" {
		return fmt.Errorf("Visible DNS configuration cannot refer to FakeIP Server, please choose whether to use FakeIP in DNS mode")
	}
	servers, err := svc.store.ListDNSServers()
	if err != nil {
		return fmt.Errorf("Reading DNS Server failed: %w", err)
	}
	for _, server := range servers {
		if server.Tag == tag && server.ServerType == "fakeip" {
			return fmt.Errorf("Visible DNS configuration cannot refer to FakeIP Server, please choose whether to use FakeIP in DNS mode")
		}
	}
	return nil
}

func (svc *DNSService) DeleteDNSRule(id int64) error {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	err := svc.store.DeleteDNSRule(id)
	if err == nil && svc.geoRules != nil {
		svc.geoRules.ScheduleGeoRules()
	}
	return err
}

func (svc *DNSService) ReorderDNSRules(ids []int64) error {
	if len(ids) == 0 {
		return fmt.Errorf("DNS rule ID cannot be empty")
	}
	seen := make(map[int64]bool, len(ids))
	for _, id := range ids {
		if id <= 0 || seen[id] {
			return fmt.Errorf("DNS rule ID invalid or duplicated")
		}
		seen[id] = true
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	logging.Info("dns.rule.reorder", "Adjustments %d  Order of DNS rules", len(ids))
	return svc.store.ReorderDNSRules(ids)
}

// DNS Global Settings

func (svc *DNSService) GetDNSGlobalSettings() (*model.DNSGlobalSettings, error) {
	settings, err := svc.store.GetDNSGlobalSettings()
	if err != nil {
		return nil, err
	}
	settings.IndependentCacheSupported = svc.independentCacheSupported()
	if !settings.IndependentCacheSupported {
		settings.IndependentCache = false
	}
	applyDNSMode(settings)
	return settings, nil
}

func (svc *DNSService) SetDNSGlobalSettings(req *model.DNSGlobalSettings) error {
	if req == nil {
		return fmt.Errorf("DNS global settings cannot be empty")
	}
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	svc.cacheMu.Lock()
	defer svc.cacheMu.Unlock()
	req.ProxyFinal = strings.TrimSpace(req.ProxyFinal)
	if err := svc.validateProxyDNSFinal(req.ProxyFinal); err != nil {
		return err
	}
	if err := svc.rejectFakeIPServerReference(req.Final); err != nil {
		return err
	}
	supported := svc.independentCacheSupported()
	req.IndependentCacheSupported = supported
	if !supported {
		req.IndependentCache = false
	}
	for _, pool := range []struct {
		value string
		ipv4  bool
	}{{req.FakeIPInet4Range, true}, {req.FakeIPInet6Range, false}} {
		if pool.value == "" {
			continue
		}
		prefix, err := netip.ParsePrefix(pool.value)
		if err != nil || prefix.Addr().Is4In6() || prefix.Addr().Is4() != pool.ipv4 {
			return fmt.Errorf("FakeIP Address Pool must be valid for the address family")
		}
	}
	applyDNSMode(req)
	if err := svc.store.SetDNSGlobalSettingsForCore(req, supported); err != nil {
		logging.Error("dns.global.update", "Failed to save DNS mode: %v", err)
		return err
	}
	logging.Info("dns.global.update", "DNS Mode =%s, Agent DNS Final=%s", dnsModeName(req.FakeIPEnabled), req.ProxyFinal)
	return nil
}

func (svc *DNSService) validateProxyDNSFinal(tag string) error {
	if tag == "" {
		return nil
	}
	servers, err := svc.store.ListDNSServers()
	if err != nil {
		return fmt.Errorf("Reading DNS Server failed: %w", err)
	}
	for _, server := range servers {
		if server.Tag != tag {
			continue
		}
		if !server.Enabled {
			return fmt.Errorf("Proxy DNS final server %s is disabled", tag)
		}
		if !isStrategyDNSRemoteType(server.ServerType) {
			return fmt.Errorf("Proxy DNS final server %s uses type %s, which does not support remote queries", tag, server.ServerType)
		}
		return nil
	}
	return fmt.Errorf("Proxy DNS final server %s does not exist", tag)
}

func (svc *DNSService) MigrateIndependentCache(version string) (bool, error) {
	releaseConfigUpdate := svc.store.HoldConfigUpdate()
	defer releaseConfigUpdate()
	svc.cacheMu.Lock()
	defer svc.cacheMu.Unlock()
	if strings.TrimSpace(version) == "" {
		version = svc.coreVersion()
	}
	if strings.TrimSpace(version) == "" {
		return false, nil
	}
	supported := singboxSupportsDNSIndependentCache(version)
	migrated, err := svc.store.MigrateDNSIndependentCache(supported)
	if err != nil {
		return false, err
	}
	if migrated {
		logging.Info("dns.global.migrate", "DNS Cache Configuration Fits to Current Core")
	}
	return migrated, nil
}

func (svc *DNSService) independentCacheSupported() bool {
	return singboxSupportsDNSIndependentCache(svc.coreVersion())
}

func (svc *DNSService) coreVersion() string {
	if svc.readCoreVersion != nil {
		return svc.readCoreVersion()
	}
	return linkedCoreVersion()
}

func applyDNSMode(settings *model.DNSGlobalSettings) {
	if settings != nil && !settings.FakeIPEnabled {
		// Real-IP routing needs domains even for traffic without sniffable payloads.
		settings.ReverseMapping = true
	}
}

func dnsModeName(fakeIP bool) string {
	if fakeIP {
		return "fake-ip"
	}
	return "redir-host"
}

func retainFakeIPMappings(settings *model.DNSGlobalSettings) bool {
	// A dormant transport restores persisted mappings for clients still holding
	// old FakeIP answers, including through Mixed proxies. Only fake-ip mode
	// adds the DNS allocation rule; retaining mappings is independent of inbound.
	return settings != nil && settings.Enabled
}
